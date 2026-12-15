'use strict';

console.log('::warning title=Experimental action::This action is experimental and outside the v1.0.0 stability promise. It is intended to become a supported offering, but may change or be removed without a major version bump until it graduates.');

const fs = require('node:fs');
const process = require('node:process');
const {getInput, getToken, parseBool, parseList} = require('../shared/inputs.js');

const REPO_RE = /^[^/\s]+\/[^/\s]+$/;

function parseConfig(env = process.env) {
  const repository = getInput('repository', env) || env.GITHUB_REPOSITORY || '';
  if (!REPO_RE.test(repository)) {
    throw new Error(`Input 'repository' must be <owner>/<repo>; got '${repository}'.`);
  }

  const token = getToken(env);
  if (!token) {
    throw new Error("Input 'token' is empty.");
  }

  const apiUrl = (env.GITHUB_API_URL || '').replace(/\/+$/, '');
  if (!apiUrl) {
    throw new Error('GITHUB_API_URL is not set.');
  }

  const serverUrl = (env.GITHUB_SERVER_URL || 'https://github.com').replace(/\/+$/, '');
  const runId = env.GITHUB_RUN_ID || '';
  const runUrl = runId ? `${serverUrl}/${repository}/actions/runs/${runId}` : '';

  const environments = parseList(getInput('environments', env) || 'test\nprod', 'environments');
  const reqRevRaw =
    'INPUT_REQUIRE_REVIEWERS_ENVIRONMENTS' in env
      ? getInput('require_reviewers_environments', env)
      : 'prod';
  const requireReviewersEnvs = new Set(parseList(reqRevRaw, 'require_reviewers_environments'));
  const checkSecretScanning = parseBool(
    getInput('check_secret_scanning', env),
    'check_secret_scanning',
    true
  );
  const openIssue = parseBool(getInput('open_issue', env), 'open_issue', true);
  const issueTitle =
    getInput('issue_title', env) || 'chore: configuration audit drift detected';
  const dryRun = parseBool(getInput('dry_run', env), 'dry_run', false);

  return {
    repository,
    token,
    apiUrl,
    runUrl,
    environments,
    requireReviewersEnvs,
    checkSecretScanning,
    openIssue,
    issueTitle,
    dryRun,
    outputPath: env.GITHUB_OUTPUT || '',
    summaryPath: env.GITHUB_STEP_SUMMARY || '',
  };
}

async function githubRequest(url, token, {method = 'GET', body} = {}, fetchImpl = fetch) {
  const headers = {
    Authorization: `Bearer ${token}`,
    Accept: 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
  };
  const init = {method, headers};
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(body);
  }
  const res = await fetchImpl(url, init);
  let parsed = null;
  const text = await res.text();
  if (text) {
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = text;
    }
  }
  return {ok: res.ok, status: res.status, body: parsed};
}

async function fetchDeploymentBranchPolicies(apiUrl, repository, envName, token, fetchImpl) {
  const policies = [];
  for (let page = 1; ; page++) {
    const url = `${apiUrl}/repos/${repository}/environments/${encodeURIComponent(envName)}/deployment-branch-policies?per_page=100&page=${page}`;
    const res = await githubRequest(url, token, {}, fetchImpl);
    if (!res.ok) {
      throw new Error(
        `Failed to read deployment branch policies for '${envName}' (HTTP ${res.status}).`
      );
    }
    const batch = Array.isArray(res.body?.branch_policies) ? res.body.branch_policies : [];
    policies.push(...batch);
    if (batch.length < 100) break;
  }
  return policies;
}

async function checkEnvironment(cfg, envName, addFinding, fetchImpl) {
  const url = `${cfg.apiUrl}/repos/${cfg.repository}/environments/${encodeURIComponent(envName)}`;
  const res = await githubRequest(url, cfg.token, {}, fetchImpl);
  if (!res.ok) {
    addFinding(`Environment \`${envName}\` missing or unreadable (HTTP ${res.status}).`);
    return;
  }

  const envBody = res.body || {};
  if (cfg.requireReviewersEnvs.has(envName)) {
    const rules = Array.isArray(envBody.protection_rules) ? envBody.protection_rules : [];
    const reviewerCount = rules
      .filter(r => r && r.type === 'required_reviewers')
      .reduce((sum, r) => sum + (Array.isArray(r.reviewers) ? r.reviewers.length : 0), 0);
    if (reviewerCount === 0) {
      addFinding(`Environment \`${envName}\` has no required reviewers configured.`);
    }
  }

  const branchPolicy = envBody.deployment_branch_policy || {};
  const protectedBranches = branchPolicy.protected_branches === true;
  const customPolicies = branchPolicy.custom_branch_policies === true;

  if (!protectedBranches && !customPolicies) {
    addFinding(`Environment \`${envName}\` has no deployment branch policy configured.`);
    return;
  }

  if (customPolicies) {
    const policies = await fetchDeploymentBranchPolicies(
      cfg.apiUrl,
      cfg.repository,
      envName,
      cfg.token,
      fetchImpl
    );
    if (policies.length === 0) {
      addFinding(
        `Environment \`${envName}\` has custom branch policies enabled but no allowed patterns.`
      );
      return;
    }

    if (envName === 'prod') {
      const ok = policies.some(
        p => p && (p.name === 'main' || (p.type === 'tag' && String(p.name || '').startsWith('v')))
      );
      if (!ok) {
        addFinding(
          `Environment \`${envName}\` deployment branch policies do not cover \`main\` or \`v*\` release tags.`
        );
      }
    } else {
      const ok = policies.some(p => p && p.name === 'main');
      if (!ok) {
        addFinding(
          `Environment \`${envName}\` deployment branch policies do not cover \`main\`.`
        );
      }
    }
  }
}

async function checkSecretScanning(cfg, addFinding, fetchImpl) {
  const res = await githubRequest(
    `${cfg.apiUrl}/repos/${cfg.repository}`,
    cfg.token,
    {},
    fetchImpl
  );
  if (!res.ok) {
    addFinding(`Repository \`${cfg.repository}\` settings unreadable (HTTP ${res.status}).`);
    return;
  }

  const sec = res.body?.security_and_analysis;
  if (!sec) {
    addFinding(
      'Repository `security_and_analysis` settings are not readable by `GITHUB_TOKEN`; secret scanning and push protection could not be verified.'
    );
    return;
  }

  const ssStatus = sec.secret_scanning?.status || 'disabled';
  const ppStatus = sec.secret_scanning_push_protection?.status || 'disabled';
  if (ssStatus !== 'enabled') {
    addFinding(`Secret scanning is not enabled (status: \`${ssStatus}\`).`);
  }
  if (ppStatus !== 'enabled') {
    addFinding(`Secret scanning push protection is not enabled (status: \`${ppStatus}\`).`);
  }
}

async function upsertDriftIssue(cfg, reportBody, fetchImpl) {
  let existing = null;
  for (let page = 1; ; page++) {
    const listUrl = `${cfg.apiUrl}/repos/${cfg.repository}/issues?state=open&per_page=100&page=${page}`;
    const res = await githubRequest(listUrl, cfg.token, {}, fetchImpl);
    if (!res.ok) {
      throw new Error(`Failed to list open issues (HTTP ${res.status}).`);
    }
    const items = Array.isArray(res.body) ? res.body : [];
    existing = items.find(i => i && !i.pull_request && i.title === cfg.issueTitle) || null;
    if (existing || items.length < 100) break;
  }

  if (existing) {
    const patchRes = await githubRequest(
      `${cfg.apiUrl}/repos/${cfg.repository}/issues/${existing.number}`,
      cfg.token,
      {method: 'PATCH', body: {body: reportBody}},
      fetchImpl
    );
    if (!patchRes.ok) {
      throw new Error(`Failed to update issue #${existing.number} (HTTP ${patchRes.status}).`);
    }
    return String(existing.number);
  }

  const createRes = await githubRequest(
    `${cfg.apiUrl}/repos/${cfg.repository}/issues`,
    cfg.token,
    {method: 'POST', body: {title: cfg.issueTitle, body: reportBody}},
    fetchImpl
  );
  if (!createRes.ok) {
    throw new Error(`Failed to create drift issue (HTTP ${createRes.status}).`);
  }
  return String(createRes.body?.number ?? '');
}

function writeOutputs(outputPath, values) {
  if (!outputPath) return;
  const lines = Object.entries(values).map(([k, v]) => `${k}=${String(v ?? '')}`);
  fs.appendFileSync(outputPath, `${lines.join('\n')}\n`, 'utf8');
}

function writeSummary(summaryPath, markdown) {
  if (!summaryPath) return;
  fs.appendFileSync(summaryPath, `${markdown}\n`, 'utf8');
}

async function runAudit(env = process.env, fetchImpl = fetch, log = console) {
  const cfg = parseConfig(env);
  const findings = [];
  const addFinding = msg => {
    findings.push(msg);
    log.log(`::warning::${msg}`);
  };

  for (const envName of cfg.environments) {
    await checkEnvironment(cfg, envName, addFinding, fetchImpl);
  }

  if (cfg.checkSecretScanning) {
    await checkSecretScanning(cfg, addFinding, fetchImpl);
  }

  let issueNumber = '';
  if (findings.length === 0) {
    const okMsg = 'Configuration audit passed: no drift detected.';
    log.log(okMsg);
    writeSummary(cfg.summaryPath, okMsg);
  } else {
    const reportLines = ['## Configuration Audit Drift Detected', ''];
    if (cfg.runUrl) {
      reportLines.push(`Run: ${cfg.runUrl}`, '');
    }
    for (const f of findings) {
      reportLines.push(`- ${f}`);
    }
    const reportBody = reportLines.join('\n');
    writeSummary(cfg.summaryPath, reportBody);
    log.log(reportBody);

    if (cfg.openIssue && !cfg.dryRun) {
      try {
        issueNumber = await upsertDriftIssue(cfg, reportBody, fetchImpl);
      } catch (err) {
        log.log(`::warning::${err.message}`);
      }
    }
  }

  const passed = findings.length === 0;
  writeOutputs(cfg.outputPath, {
    passed: String(passed),
    findings_count: String(findings.length),
    findings: JSON.stringify(findings),
    issue_number: issueNumber,
  });

  return {
    passed,
    findings,
    issueNumber,
    dryRun: cfg.dryRun,
  };
}

async function main() {
  try {
    const result = await runAudit();
    if (!result.passed && !result.dryRun) {
      process.exitCode = 1;
    }
  } catch (err) {
    console.error(`::error::${err.message}`);
    process.exitCode = 1;
  }
}

if (require.main === module) {
  main();
}

module.exports = {
  parseConfig,
  runAudit,
};
