const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const path = require('node:path');
const test = require('node:test');

const workflow = path.join(__dirname, '../.github/workflows/propose-gitops.yml');
const caller = path.join(__dirname, '../examples/darkphoton-caller.yml');
const readYaml = file => JSON.parse(execFileSync('yq', ['-o=json', '.', file], {encoding: 'utf8'}));
const script = execFileSync('yq', [
  '-r', '.jobs.propose.steps[] | select(.id == "proposal") | .with.script', workflow,
], {encoding: 'utf8'});
const execute = new (Object.getPrototypeOf(async function () {}).constructor)('github', 'core', 'require', script);
const digest = `sha256:${'a'.repeat(64)}`;
const sha = 'b'.repeat(40);
const repository = '123456789012.dkr.ecr.us-east-1.amazonaws.com/site';
const chartUrl = 'https://github.com/example/site.git';

async function run({values, application, head, pulls = []}) {
  const files = {
    'values.json': JSON.stringify(values),
    'application.json': JSON.stringify(application),
  };
  const calls = [];
  const output = {};
  const request = (name, result) => async args => {
    calls.push({name, args});
    return {data: typeof result === 'function' ? result(args) : result};
  };
  const github = {rest: {
    git: {
      getRef: async args => {
        calls.push({name: 'getRef', args});
        if (args.ref === 'heads/main') return {data: {object: {sha: 'base'}}};
        if (head) return {data: {object: {sha: head}}};
        throw Object.assign(new Error('not found'), {status: 404});
      },
      getCommit: request('getCommit', {tree: {sha: 'base-tree'}}),
      createTree: request('createTree', {sha: 'new-tree'}),
      createCommit: request('createCommit', {sha: 'new-commit'}),
      createRef: request('createRef', {}),
      updateRef: request('updateRef', {}),
    },
    repos: {
      getContent: request('getContent', ({path: file}) => ({
        type: 'file', encoding: 'base64',
        content: Buffer.from(files[file]).toString('base64'),
      })),
    },
    pulls: {
      list: request('listPulls', pulls),
      create: request('createPull', {html_url: 'https://example.test/pr/1'}),
      update: request('updatePull', {html_url: 'https://example.test/pr/1'}),
    },
  }};
  const core = {setOutput: (key, value) => { output[key] = value; }, notice: () => {}};
  const original = {...process.env};
  Object.assign(process.env, {
    OWNER: 'example', REPO: 'gitops', BASE: 'main', VALUES_FILE: 'values.json',
    APPLICATION_FILE: 'application.json', CHART_REPOSITORY_URL: chartUrl,
    IMAGE_REPOSITORY: repository, IMAGE_DIGEST: digest, SOURCE_REPOSITORY: 'example/site',
    SOURCE_REF: 'refs/heads/feature', SOURCE_SHA: sha, RUN_URL: 'https://example.test/run/1',
  });
  try {
    await execute(github, core, require);
    return {calls, output, files};
  } finally {
    process.env = original;
  }
}

function application(revision = 'old') {
  return {spec: {sources: [{repoURL: chartUrl, targetRevision: revision}]}};
}

test('caller supplies the configured production account and region', () => {
  const example = readYaml(caller);
  assert.equal(example.jobs.publish.with['aws-account-id'], '${{ vars.AWS_PRODUCTION_ACCOUNT_ID }}');
  assert.equal(example.jobs.publish.with['aws-region'], '${{ vars.AWS_DEFAULT_REGION }}');
});

test('both callers explicitly pass the required GitHub App credentials', () => {
  const called = readYaml(workflow);
  const example = readYaml(caller);
  assert.equal(called.jobs.propose.environment, '${{ inputs.environment }}');
  assert.equal(example.jobs.staging.with.environment, 'gitops-staging');
  assert.equal(example.jobs.production.with.environment, 'gitops-production');
  for (const name of ['APP_CLIENT_ID', 'APP_PRIVATE_KEY']) {
    assert.equal(called.on.workflow_call.secrets[name].required, true);
    for (const job of ['staging', 'production']) {
      assert.equal(example.jobs[job].secrets[name], `\${{ secrets.${name} }}`);
    }
  }
  const workflows = {
    version: 'release-version', publish: 'build-publish', record: 'record-release',
    staging: 'propose-gitops', production: 'propose-gitops',
  };
  const revision = example.jobs.publish.uses.split('@')[1];
  assert.match(revision, /^[0-9a-f]{40}$/);
  for (const [job, name] of Object.entries(workflows)) {
    assert.equal(example.jobs[job].uses, `darkphotonllc/.github/.github/workflows/${name}.yml@${revision}`);
  }
  for (const job of ['staging', 'production']) {
    assert.equal(example.jobs[job].with['chart-repository-url'], 'https://github.com/darkphotonllc/app-darkphoton-io.git');
  }
});

test('proposes the published image digest and matching chart commit', async () => {
  const result = await run({values: {image: {repository: 'old', tag: 'old'}}, application: application()});
  const tree = result.calls.find(call => call.name === 'createTree').args.tree;
  assert.deepEqual(JSON.parse(tree[0].content).image, {repository, tag: 'old', digest});
  assert.equal(JSON.parse(tree[1].content).spec.sources[0].targetRevision, sha);
  assert.ok(result.calls.some(call => call.name === 'createRef'));
  assert.equal(result.output['pull-request-url'], 'https://example.test/pr/1');
});

test('updates the existing branch and pull request', async () => {
  const result = await run({
    values: {image: {repository: 'old'}}, application: application(),
    head: 'previous-head', pulls: [{number: 7}],
  });
  assert.deepEqual(result.calls.find(call => call.name === 'createCommit').args.parents, ['previous-head']);
  assert.equal(result.calls.find(call => call.name === 'updateRef').args.force, false);
  assert.equal(result.calls.find(call => call.name === 'updatePull').args.pull_number, 7);
});

test('does not open a PR if the base already selects the release', async () => {
  const result = await run({values: {image: {repository, digest}}, application: application(sha)});
  assert.ok(!result.calls.some(call => call.name === 'createTree' || call.name === 'createPull'));
});

test('clears a stale automation branch without rewriting unchanged base files', async () => {
  const result = await run({
    values: {image: {repository, digest}}, application: application(sha),
    head: 'previous-head', pulls: [{number: 7}],
  });
  const tree = result.calls.find(call => call.name === 'createTree').args.tree;
  assert.equal(tree[0].content, result.files['values.json']);
  assert.equal(tree[1].content, result.files['application.json']);
});

test('rejects ambiguous chart sources', async () => {
  const app = application();
  app.spec.sources.push({repoURL: chartUrl, targetRevision: 'other'});
  await assert.rejects(run({values: {image: {}}, application: app}), /exactly one source/);
});
