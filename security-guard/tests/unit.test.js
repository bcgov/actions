'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {parseInputs, globToRegex, runGuard} = require('../index.js');

function baseEnv(overrides = {}) {
  return {
    INPUT_TARGET: 'prod',
    INPUT_ENVIRONMENT: 'prod',
    INPUT_TAG: '123',
    INPUT_OC_NAMESPACE: 'abc123-prod',
    INPUT_TOKEN: 'ghs_test_token',
    GITHUB_REPOSITORY: 'bcgov/quickstart-openshift',
    GITHUB_API_URL: 'https://api.github.com',
    GITHUB_REF: 'refs/heads/main',
    GITHUB_REF_NAME: 'main',
    GITHUB_REF_TYPE: 'branch',
    GITHUB_EVENT_NAME: 'push',
    ...overrides,
  };
}

function mockFetch(routes) {
  return async (url) => {
    for (const [pattern, response] of Object.entries(routes)) {
      if (url.endsWith(pattern)) {
        return {
          ok: response.status >= 200 && response.status < 300,
          status: response.status,
          text: async () => JSON.stringify(response.body ?? {}),
        };
      }
    }
    return {ok: false, status: 404, text: async () => '{"message":"Not Found"}'};
  };
}

test('parseInputs rejects invalid target and tag', () => {
  assert.throws(
    () => parseInputs(baseEnv({INPUT_TARGET: 'staging; rm -rf'})),
    /Input 'target'/
  );
  assert.throws(
    () => parseInputs(baseEnv({INPUT_TAG: '123 && whoami'})),
    /Input 'tag'/
  );
  assert.doesNotThrow(() =>
    parseInputs(baseEnv({INPUT_TARGET: '42', INPUT_OC_NAMESPACE: 'abc123-dev'}))
  );
});

test('runGuard fails closed when test/prod has no environment', async () => {
  await assert.rejects(
    () => runGuard(baseEnv({INPUT_TARGET: 'test', INPUT_ENVIRONMENT: '', INPUT_OC_NAMESPACE: 'abc123-test'}), mockFetch({})),
    /GitHub Environments not used/
  );
});

test('runGuard blocks cross-namespace deploys', async () => {
  await assert.rejects(
    () => runGuard(baseEnv({INPUT_TARGET: 'prod', INPUT_OC_NAMESPACE: 'abc123-test'}), mockFetch({})),
    /Cross-namespace deploy blocked/
  );
});

test('runGuard blocks PR refs for test and prod', async () => {
  await assert.rejects(
    () =>
      runGuard(
        baseEnv({
          INPUT_TARGET: 'test',
          INPUT_ENVIRONMENT: 'test',
          INPUT_OC_NAMESPACE: 'abc123-test',
          GITHUB_EVENT_NAME: 'pull_request',
          GITHUB_REF: 'refs/pull/10/merge',
        }),
        mockFetch({})
      ),
    /PR ref .* is not allowed/
  );
});

test('runGuard fails when prod lacks required_reviewers', async () => {
  const fetchFn = mockFetch({
    '/environments/prod': {
      status: 200,
      body: {
        protection_rules: [],
        deployment_branch_policy: {protected_branches: false, custom_branch_policies: true},
      },
    },
  });
  await assert.rejects(
    () => runGuard(baseEnv(), fetchFn),
    /no required reviewers configured/
  );
});

test('runGuard fails when environment lacks deployment_branch_policy', async () => {
  const fetchFn = mockFetch({
    '/environments/test': {
      status: 200,
      body: {
        protection_rules: [],
        deployment_branch_policy: null,
      },
    },
  });
  await assert.rejects(
    () =>
      runGuard(
        baseEnv({INPUT_TARGET: 'test', INPUT_ENVIRONMENT: 'test', INPUT_OC_NAMESPACE: 'abc123-test'}),
        fetchFn
      ),
    /no deployment branch policy configured/
  );
});

test('runGuard passes when prod has reviewers and custom branch policy matches main', async () => {
  const fetchFn = mockFetch({
    '/environments/prod': {
      status: 200,
      body: {
        protection_rules: [{type: 'required_reviewers', reviewers: [{id: 1}]}],
        deployment_branch_policy: {protected_branches: false, custom_branch_policies: true},
      },
    },
    '/environments/prod/deployment-branch-policies?per_page=100&page=1': {
      status: 200,
      body: {
        total_count: 2,
        branch_policies: [
          {name: 'main', type: 'branch'},
          {name: 'v*', type: 'tag'},
        ],
      },
    },
  });
  const res = await runGuard(baseEnv(), fetchFn);
  assert.equal(res.status, 'ok');
  assert.equal(res.zone, 'prod');
});

test('runGuard fails when ref does not match custom branch policy', async () => {
  const fetchFn = mockFetch({
    '/environments/prod': {
      status: 200,
      body: {
        protection_rules: [{type: 'required_reviewers', reviewers: [{id: 1}]}],
        deployment_branch_policy: {protected_branches: false, custom_branch_policies: true},
      },
    },
    '/environments/prod/deployment-branch-policies?per_page=100&page=1': {
      status: 200,
      body: {
        total_count: 1,
        branch_policies: [{name: 'main', type: 'branch'}],
      },
    },
  });
  await assert.rejects(
    () => runGuard(baseEnv({GITHUB_REF_NAME: 'feature/x'}), fetchFn),
    /not allowed by deployment branch policies/
  );
});

test('globToRegex matches branch and tag patterns safely', () => {
  assert.equal(globToRegex('v*').test('v1.2.3'), true);
  assert.equal(globToRegex('main').test('main-other'), false);
  assert.equal(globToRegex('release-?').test('release-1'), true);
});

test('runGuard rejects environment mismatch with protected target', async () => {
  await assert.rejects(
    () =>
      runGuard(
        baseEnv({INPUT_TARGET: 'prod', INPUT_ENVIRONMENT: 'test'}),
        mockFetch({})
      ),
    /does not match target/
  );
});

test('runGuard blocks pull_request_target for test/prod', async () => {
  await assert.rejects(
    () =>
      runGuard(
        baseEnv({
          INPUT_TARGET: 'prod',
          INPUT_ENVIRONMENT: 'prod',
          GITHUB_EVENT_NAME: 'pull_request_target',
          GITHUB_REF: 'refs/heads/main',
        }),
        mockFetch({})
      ),
    /PR ref .* is not allowed/
  );
});

test('runGuard handles protected_branches pass and fail', async () => {
  const passFetch = mockFetch({
    '/environments/test': {
      status: 200,
      body: {
        protection_rules: [],
        deployment_branch_policy: {protected_branches: true, custom_branch_policies: false},
      },
    },
    '/branches/main': {status: 200, body: {name: 'main', protected: true}},
  });
  const res = await runGuard(
    baseEnv({INPUT_TARGET: 'test', INPUT_ENVIRONMENT: 'test', INPUT_OC_NAMESPACE: 'abc123-test'}),
    passFetch
  );
  assert.equal(res.status, 'ok');

  const failFetch = mockFetch({
    '/environments/test': {
      status: 200,
      body: {
        protection_rules: [],
        deployment_branch_policy: {protected_branches: true, custom_branch_policies: false},
      },
    },
    '/branches/feature%2Fx': {status: 200, body: {name: 'feature/x', protected: false}},
  });
  await assert.rejects(
    () =>
      runGuard(
        baseEnv({
          INPUT_TARGET: 'test',
          INPUT_ENVIRONMENT: 'test',
          INPUT_OC_NAMESPACE: 'abc123-test',
          GITHUB_REF_NAME: 'feature/x',
        }),
        failFetch
      ),
    /is not protected/
  );
});

test('runGuard matches tag refType and paginates deployment-branch-policies', async () => {
  const page1 = Array.from({length: 100}, (_, i) => ({name: `branch-${i}`, type: 'branch'}));
  const fetchFn = mockFetch({
    '/environments/prod': {
      status: 200,
      body: {
        protection_rules: [{type: 'required_reviewers', reviewers: [{id: 1}]}],
        deployment_branch_policy: {protected_branches: false, custom_branch_policies: true},
      },
    },
    '/environments/prod/deployment-branch-policies?per_page=100&page=1': {
      status: 200,
      body: {total_count: 101, branch_policies: page1},
    },
    '/environments/prod/deployment-branch-policies?per_page=100&page=2': {
      status: 200,
      body: {total_count: 101, branch_policies: [{name: 'v*', type: 'tag'}]},
    },
  });
  const res = await runGuard(
    baseEnv({
      GITHUB_REF: 'refs/tags/v1.0.0',
      GITHUB_REF_NAME: 'v1.0.0',
      GITHUB_REF_TYPE: 'tag',
    }),
    fetchFn
  );
  assert.equal(res.status, 'ok');
});
