'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {runAudit} = require('../index.js');

function makeRes(status, body) {
  return {
    ok: status >= 200 && status < 300,
    status,
    async text() {
      return body === undefined ? '' : JSON.stringify(body);
    },
  };
}

function baseEnv(overrides = {}) {
  return {
    GITHUB_REPOSITORY: 'bcgov/example-app',
    GITHUB_API_URL: 'https://api.github.com',
    GITHUB_SERVER_URL: 'https://github.com',
    GITHUB_RUN_ID: '12345',
    GITHUB_TOKEN: 'test-token',
    ...overrides,
  };
}

test('passes when test/prod environments and secret scanning are compliant', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'config-audit-'));
  const outputPath = path.join(tmpDir, 'output');
  const summaryPath = path.join(tmpDir, 'summary');

  const fetchMock = async url => {
    if (url.endsWith('/environments/test')) {
      return makeRes(200, {
        protection_rules: [],
        deployment_branch_policy: {protected_branches: false, custom_branch_policies: true},
      });
    }
    if (url.includes('/environments/test/deployment-branch-policies')) {
      return makeRes(200, {branch_policies: [{name: 'main', type: 'branch'}]});
    }
    if (url.endsWith('/environments/prod')) {
      return makeRes(200, {
        protection_rules: [{type: 'required_reviewers', reviewers: [{id: 1}]}],
        deployment_branch_policy: {protected_branches: false, custom_branch_policies: true},
      });
    }
    if (url.includes('/environments/prod/deployment-branch-policies')) {
      return makeRes(200, {branch_policies: [{name: 'v*', type: 'tag'}]});
    }
    if (url.endsWith('/repos/bcgov/example-app')) {
      return makeRes(200, {
        security_and_analysis: {
          secret_scanning: {status: 'enabled'},
          secret_scanning_push_protection: {status: 'enabled'},
        },
      });
    }
    throw new Error(`Unexpected URL: ${url}`);
  };

  const logs = [];
  const res = await runAudit(
    baseEnv({GITHUB_OUTPUT: outputPath, GITHUB_STEP_SUMMARY: summaryPath}),
    fetchMock,
    {log: msg => logs.push(msg)}
  );

  assert.equal(res.passed, true);
  assert.deepEqual(res.findings, []);
  assert.equal(res.issueNumber, '');

  const out = fs.readFileSync(outputPath, 'utf8');
  assert.match(out, /^passed=true$/m);
  assert.match(out, /^findings_count=0$/m);
  assert.match(fs.readFileSync(summaryPath, 'utf8'), /no drift detected/);
});

test('detects drift, creates issue, and sets findings outputs', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'config-audit-'));
  const outputPath = path.join(tmpDir, 'output');
  let createdPayload = null;

  const fetchMock = async (url, init = {}) => {
    if (url.endsWith('/environments/test')) {
      return makeRes(404, {message: 'Not Found'});
    }
    if (url.endsWith('/environments/prod')) {
      return makeRes(200, {
        protection_rules: [],
        deployment_branch_policy: {protected_branches: false, custom_branch_policies: false},
      });
    }
    if (url.endsWith('/repos/bcgov/example-app')) {
      return makeRes(200, {security_and_analysis: null});
    }
    if (url.includes('/issues?state=open') && (!init.method || init.method === 'GET')) {
      return makeRes(200, []);
    }
    if (url.endsWith('/issues') && init.method === 'POST') {
      createdPayload = JSON.parse(init.body);
      return makeRes(201, {number: 99});
    }
    throw new Error(`Unexpected request: ${init.method || 'GET'} ${url}`);
  };

  const res = await runAudit(
    baseEnv({GITHUB_OUTPUT: outputPath}),
    fetchMock,
    {log: () => {}}
  );

  assert.equal(res.passed, false);
  assert.equal(res.findings.length, 4);
  assert.equal(res.issueNumber, '99');
  assert.equal(createdPayload.title, 'chore: configuration audit drift detected');
  assert.match(createdPayload.body, /Environment `test` missing or unreadable/);
  assert.match(createdPayload.body, /Environment `prod` has no required reviewers configured/);
  assert.match(createdPayload.body, /Environment `prod` has no deployment branch policy configured/);
  assert.match(createdPayload.body, /security_and_analysis/);
  assert.match(fs.readFileSync(outputPath, 'utf8'), /^issue_number=99$/m);
});

test('updates existing open drift issue instead of creating a duplicate', async () => {
  let patchedUrl = '';
  const fetchMock = async (url, init = {}) => {
    if (url.endsWith('/environments/test') || url.endsWith('/environments/prod')) {
      return makeRes(404, {});
    }
    if (url.endsWith('/repos/bcgov/example-app')) {
      return makeRes(200, {
        security_and_analysis: {
          secret_scanning: {status: 'disabled'},
          secret_scanning_push_protection: {status: 'enabled'},
        },
      });
    }
    if (url.includes('/issues?state=open')) {
      return makeRes(200, [{number: 42, title: 'chore: configuration audit drift detected'}]);
    }
    if (url.endsWith('/issues/42') && init.method === 'PATCH') {
      patchedUrl = url;
      return makeRes(200, {number: 42});
    }
    throw new Error(`Unexpected request: ${init.method || 'GET'} ${url}`);
  };

  const res = await runAudit(baseEnv(), fetchMock, {log: () => {}});
  assert.equal(res.passed, false);
  assert.equal(res.issueNumber, '42');
  assert.match(patchedUrl, /\/issues\/42$/);
});

test('dry_run detects findings without creating issues', async () => {
  let issueApiCalled = false;
  const fetchMock = async url => {
    if (url.includes('/issues')) {
      issueApiCalled = true;
    }
    if (url.endsWith('/environments/test') || url.endsWith('/environments/prod')) {
      return makeRes(404, {});
    }
    if (url.endsWith('/repos/bcgov/example-app')) {
      return makeRes(200, {
        security_and_analysis: {
          secret_scanning: {status: 'enabled'},
          secret_scanning_push_protection: {status: 'enabled'},
        },
      });
    }
    throw new Error(`Unexpected URL: ${url}`);
  };

  const res = await runAudit(baseEnv({INPUT_DRY_RUN: 'true'}), fetchMock, {log: () => {}});
  assert.equal(res.passed, false);
  assert.equal(res.dryRun, true);
  assert.equal(issueApiCalled, false);
  assert.equal(res.issueNumber, '');
});

test('rejects invalid repository input', async () => {
  await assert.rejects(
    () => runAudit(baseEnv({GITHUB_REPOSITORY: 'invalid-repo'})),
    /Input 'repository' must be <owner>\/<repo>/
  );
});
