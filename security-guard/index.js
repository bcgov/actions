'use strict';

console.log('::warning title=Experimental action::This action is experimental and outside the v1.0.0 stability promise. It is intended to become a supported offering, but may change or be removed without a major version bump until it graduates.');

const process = require('node:process');
const {getInput, getToken} = require('../shared/inputs.js');

const TAG_RE = /^[A-Za-z0-9_.-]+$/;
const PR_RE = /^[1-9][0-9]*$/;
const ZONES = new Set(['dev', 'test', 'prod']);

function parseInputs(env = process.env) {
  const target = getInput('target', env);
  if (!ZONES.has(target) && !PR_RE.test(target)) {
    throw new Error(
      `Input 'target' must be dev, test, prod, or a positive integer PR number; got '${target}'.`
    );
  }

  const tag = getInput('tag', env);
  if (tag && !TAG_RE.test(tag)) {
    throw new Error(
      `Input 'tag' must match ^[A-Za-z0-9_.-]+$; got '${tag}'.`
    );
  }

  const environment = getInput('environment', env);
  const ocNamespace = getInput('oc_namespace', env);
  const token = getToken(env);
  if (!token) {
    throw new Error("Input 'token' is empty.");
  }

  const repository = env.GITHUB_REPOSITORY || '';
  if (!/^[^/\s]+\/[^/\s]+$/.test(repository)) {
    throw new Error('GITHUB_REPOSITORY is not set to <owner>/<repo>.');
  }

  const apiUrl = (env.GITHUB_API_URL || '').replace(/\/+$/, '');
  if (!apiUrl) {
    throw new Error('GITHUB_API_URL is not set.');
  }

  const ref = env.GITHUB_REF || '';
  const refName = env.GITHUB_REF_NAME || '';
  const refType = env.GITHUB_REF_TYPE || (ref.startsWith('refs/tags/') ? 'tag' : 'branch');
  const eventName = env.GITHUB_EVENT_NAME || '';

  return {
    target,
    zone: PR_RE.test(target) ? 'dev' : target,
    environment,
    tag,
    ocNamespace,
    token,
    repository,
    apiUrl,
    ref,
    refName,
    refType,
    eventName,
  };
}

function globToRegex(pattern) {
  const escaped = String(pattern).replace(/[.+^${}()|[\]\\]/g, '\\$&');
  const regexStr = escaped.replace(/\*/g, '.*').replace(/\?/g, '.');
  return new RegExp(`^${regexStr}$`);
}

function matchesPolicy(policy, refName, refType) {
  const policyType = policy.type || 'branch';
  if (policyType !== refType) return false;
  return globToRegex(policy.name).test(refName);
}

async function githubGetJson(url, token, fetchImpl = fetch) {
  const res = await fetchImpl(url, {
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
    },
  });
  let body = null;
  const text = await res.text();
  if (text) {
    try {
      body = JSON.parse(text);
    } catch {
      body = text;
    }
  }
  return {ok: res.ok, status: res.status, body};
}

async function runGuard(env = process.env, fetchImpl = fetch) {
  const cfg = parseInputs(env);
  const isProtectedZone = cfg.zone === 'test' || cfg.zone === 'prod';

  if (cfg.ocNamespace && !cfg.ocNamespace.endsWith(`-${cfg.zone}`)) {
    throw new Error(
      `Cross-namespace deploy blocked: oc_namespace '${cfg.ocNamespace}' does not match target '${cfg.target}' (-${cfg.zone}).`
    );
  }

  if (isProtectedZone) {
    if (!cfg.environment) {
      throw new Error('GitHub Environments not used');
    }
    const envLower = cfg.environment.toLowerCase();
    if (envLower !== cfg.zone && !envLower.endsWith(`-${cfg.zone}`)) {
      throw new Error(
        `Environment '${cfg.environment}' does not match target '${cfg.target}' (${cfg.zone}).`
      );
    }
    if (
      cfg.eventName === 'pull_request' ||
      cfg.eventName === 'pull_request_target' ||
      cfg.ref.startsWith('refs/pull/')
    ) {
      throw new Error(
        `PR ref '${cfg.ref || cfg.eventName}' is not allowed to deploy to '${cfg.zone}'.`
      );
    }
  }

  if (!cfg.environment) {
    return {status: 'ok', zone: cfg.zone, environment: null};
  }

  const envUrl = `${cfg.apiUrl}/repos/${cfg.repository}/environments/${encodeURIComponent(cfg.environment)}`;
  const envRes = await githubGetJson(envUrl, cfg.token, fetchImpl);
  if (!envRes.ok || !envRes.body || typeof envRes.body !== 'object') {
    throw new Error(
      `Environment '${cfg.environment}' does not exist or cannot be verified (HTTP ${envRes.status}).`
    );
  }

  const envData = envRes.body;

  if (cfg.zone === 'prod') {
    const rules = Array.isArray(envData.protection_rules)
      ? envData.protection_rules
      : [];
    const hasReviewers = rules.some(
      (r) =>
        r &&
        r.type === 'required_reviewers' &&
        Array.isArray(r.reviewers) &&
        r.reviewers.length > 0
    );
    if (!hasReviewers) {
      throw new Error(
        `Environment '${cfg.environment}' has no required reviewers configured.`
      );
    }
  }

  const branchPolicy = envData.deployment_branch_policy;
  if (!branchPolicy) {
    throw new Error(
      `Environment '${cfg.environment}' has no deployment branch policy configured.`
    );
  }

  if (branchPolicy.protected_branches) {
    if (cfg.refType !== 'branch' || !cfg.refName) {
      throw new Error(
        `Ref '${cfg.refName}' (${cfg.refType}) is not a protected branch allowed by '${cfg.environment}'.`
      );
    }
    const branchUrl = `${cfg.apiUrl}/repos/${cfg.repository}/branches/${encodeURIComponent(cfg.refName)}`;
    const branchRes = await githubGetJson(branchUrl, cfg.token, fetchImpl);
    if (!branchRes.ok || !branchRes.body || branchRes.body.protected !== true) {
      throw new Error(
        `Branch '${cfg.refName}' is not protected as required by '${cfg.environment}'.`
      );
    }
    return {status: 'ok', zone: cfg.zone, environment: cfg.environment};
  }

  if (branchPolicy.custom_branch_policies) {
    const policies = [];
    for (let page = 1; ; page += 1) {
      const policiesUrl = `${envUrl}/deployment-branch-policies?per_page=100&page=${page}`;
      const policiesRes = await githubGetJson(policiesUrl, cfg.token, fetchImpl);
      if (
        !policiesRes.ok ||
        !policiesRes.body ||
        !Array.isArray(policiesRes.body.branch_policies)
      ) {
        throw new Error(
          `Unable to read deployment branch policies for '${cfg.environment}' (HTTP ${policiesRes.status}).`
        );
      }
      const batch = policiesRes.body.branch_policies;
      policies.push(...batch);
      const totalCount = Number(policiesRes.body.total_count ?? policies.length);
      if (batch.length < 100 || policies.length >= totalCount) {
        break;
      }
    }
    if (policies.length === 0) {
      throw new Error(
        `Environment '${cfg.environment}' has custom_branch_policies enabled but no policies configured.`
      );
    }
    if (!cfg.refName) {
      throw new Error('GITHUB_REF_NAME is empty; cannot verify branch policy.');
    }
    const allowed = policies.some((p) => matchesPolicy(p, cfg.refName, cfg.refType));
    if (!allowed) {
      throw new Error(
        `Ref '${cfg.refName}' (${cfg.refType}) is not allowed by deployment branch policies on '${cfg.environment}'.`
      );
    }
    return {status: 'ok', zone: cfg.zone, environment: cfg.environment};
  }

  throw new Error(
    `Environment '${cfg.environment}' has no active deployment branch policy.`
  );
}

if (require.main === module) {
  runGuard()
    .then((result) => {
      console.log(
        `Security guard passed (zone=${result.zone}, environment=${result.environment || 'none'}).`
      );
    })
    .catch((err) => {
      console.error(`::error::${err.message}`);
      process.exitCode = 1;
    });
}

module.exports = {
  parseInputs,
  globToRegex,
  matchesPolicy,
  runGuard,
};
