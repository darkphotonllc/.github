# Darkphoton reusable workflows

Reusable GitHub Actions workflows for publishing application images and
proposing GitOps changes. A caller must invoke a reviewed, published commit in
`darkphotonllc/.github` for these workflows to run.
The website is documented in
[app-darkphoton-io](https://github.com/darkphotonllc/app-darkphoton-io), and deployment
configuration belongs in [gitops](https://github.com/darkphotonllc/gitops).

## Workflow contracts

| Workflow | Purpose | Required caller permissions |
| --- | --- | --- |
| `release-version.yml` | On a main-branch push, calculate a stable version from Git tags and Conventional Commit messages. | `contents: read` |
| `build-publish.yml` | On a branch push, build and publish a multi-architecture image to ECR; return the repository and digest. | `contents: read`, `id-token: write` |
| `record-release.yml` | After publication, create the matching `v<version>` Git tag on the source commit. | `contents: write` |
| `propose-gitops.yml` | Propose the digest and source chart commit in a GitOps branch and open or update a PR. | `contents: read`; GitHub App access to GitOps |

[examples/darkphoton-caller.yml](examples/darkphoton-caller.yml) shows how to
connect the jobs after tests pass. It is an example, not an installed caller.
Before using it:

1. The example pins all workflows to a published full commit SHA. Review that
   revision before use; when updating the publisher pin, coordinate it with the
   production IAM trust. Workflow files must remain under
   `.github/workflows/`; the caller reference includes `.github` twice because
   it is both the repository name and part of the workflow path. A public caller needs a public workflow
   repository; otherwise configure organization access for the private
   repository. Reusable workflows run with the **caller's** context.
2. Create and review a reachable `v0.1.0` baseline tag in the website's main
   history. The workflow fails without a stable baseline; it does not create
   the baseline. Protect release tags from deletion and modification.
3. Configure `AWS_PRODUCTION_ACCOUNT_ID`, `AWS_DEFAULT_REGION`,
   `PREVIEW_ECR_ROLE_ARN`, and `PROD_ECR_ROLE_ARN` as variables available to
   the caller. Organization variables can be used when the caller can access
   them; on GitHub Free, private repositories need their own variables. Both
   example ECR repositories are in the production AWS account. Set up separate
   AWS OIDC roles with short-lived credentials. The production role must trust
   only the protected main ref; the preview role must exclude main and be
   limited to trusted branches. The example publishes main to `darkphoton`
   and other branches to `darkphoton-preview`; scope each role to its own
   repository. Match the repository's actual GitHub OIDC subject format and
   `sts.amazonaws.com` audience. IAM branch-subject trust cannot itself
   restrict the event to a push or enforce branch protection. Neither role
   nor GitHub App is created here. The production trust must include the same
   publisher SHA used by the caller; verify the configured trust is applied
   and the actual OIDC subject matches before using production.
4. Pre-create the caller repository's `gitops-staging` and
   `gitops-production` environments. Restrict production to protected main;
   restrict staging to trusted branches. Set environment secrets
   `APP_CLIENT_ID` and `APP_PRIVATE_KEY`; the recommended design uses separate
   GitHub Apps installed only on the GitOps repository, with Contents and Pull
   requests write. The existing website staging setup instead reuses an App
   installed across the organization. Its private key can grant access beyond
   GitOps, even when the workflow requests a GitOps-only token; restrict
   trusted branch writers and protect the credential accordingly.
   The planned website production setup also reuses that App, so staging and
   production are not isolated by App identity. Prefer separate credentials
   for new integrations; do not define either secret name as a repository or
   organization secret, which could serve as a fallback if an environment
   secret is missing.
   The example explicitly passes both secret names to the called workflow;
   the called job selects the environment, whose same-named secrets take
   precedence. GitHub requires the caller to pass each name even if the secret
   exists only in the environment. The workflow rejects empty credentials.
   See [GitHub's reusable workflow documentation](https://docs.github.com/en/actions/how-tos/reuse-automations/reuse-workflows#using-inputs-and-secrets-in-a-reusable-workflow).
5. Review the referenced GitOps files and both target branches. The `staging`
   branch has the kind values and Application files; the EKS values and
   Application files must be reviewed and merged to GitOps `main` before
   production proposals. The website's installed staging caller publishes previews and
   invokes this proposal workflow using the existing cross-repository App;
   Argo CD registration and sync remain separate. The kind ECR pull Secret
   requires renewal. See
   the [application GitOps runbook](https://github.com/darkphotonllc/gitops/blob/staging/README.md).

The `.gitignore` excludes common local credentials and generated files, but
does not protect already tracked files or prevent forced additions. Review files
and scan for secrets before publication.

The GitOps Apps can write branches and propose PRs; enforce branch protection
and review on the target repository. Never run these publishing workflows on
`pull_request_target` or untrusted fork code. A contributor able to change a
branch workflow can use credentials available to that branch, so restrict
branch writers and the staging environment accordingly.

## Release and retry behavior

The version action uses the latest reachable stable `vMAJOR.MINOR.PATCH` tag.
`feat` causes a minor bump, `!` or `BREAKING CHANGE:` a major bump, and other
commits a patch bump. Breaking changes in `0.x` advance to `1.0.0`. Preserve
Conventional Commit messages when merging. This records Git tags, not GitHub
Releases or changelogs.

The example uses a unique preview tag per source commit and run, and a
production `v<version>` tag. ECR tags must be immutable. An existing tag is
reused only when each requested platform can be pulled by digest and its image
labels match the caller repository and commit; a mismatch fails. Labels are not
cryptographic provenance, and this check assumes only trusted identities can
push to the repository. Concurrent
creation of the same tag can fail; retry the failed run. A retry of the same
run reuses its tag. The Git release tag is written only after image
publication, and an existing tag must point to the same commit.

After a repository rename, an existing image can retain the old source URL in
its labels, causing a retry of that immutable tag to fail. Review the existing
image and release state and choose an explicit recovery; do not overwrite or
delete the image automatically.

Serialize the **entire caller workflow** per source ref, including version,
publish, tag, and proposal. The example uses `queue: max`: GitHub limits the
queue to 100 and does not guarantee dispatch order. A stale source-branch run
fails at version calculation or proposal, so a newer commit is not knowingly
replaced by an older PR. Review failed, canceled, or overflowed runs; no
workflow can guarantee delivery if GitHub or AWS is unavailable. A failed
proposal after tagging can be retried while the source ref still points at
that commit. When it has moved, release the newer commit and reconcile any
missing production proposal manually.

If an image was pushed but its Git tag was not recorded before main moved, the
next release can collide with that immutable image tag and will fail closed.
Review the image digest, source labels, commit and version, then explicitly
authorize recording the missing Git tag or another recovery before retrying.
Do not delete or overwrite the image as an automatic workaround.

ECR `ecr:GetAuthorizationToken` requires resource `*`. Scope the remaining
push/pull and `DescribeImages` permissions to the intended repository. The
publisher also pulls an existing tag to inspect its labels; it therefore needs
read as well as write permissions. Verify actual IAM, tag mutability, network,
and runner architecture. ECR scan-on-push is not a deployment gate.

## GitOps file contract

Both files must already exist as JSON objects on the target branch. JSON is
valid YAML and can be consumed by Argo CD and Helm. The values file must have
an `image` object; the workflow updates `image.repository` and `image.digest`
and leaves other values intact. The Argo CD Application JSON must contain a
`spec.source` or `spec.sources` entry whose `repoURL` exactly matches
`chart-repository-url`. Exactly one matching source is required; its
`targetRevision` is set to the source commit. Configure the Application to
load the values file from the GitOps repository.

Each source branch and target branch has a dedicated automation branch and
PR. The automation branch is managed entirely by the workflow: do not make
manual changes on it. Multiple staging PRs can exist simultaneously; review
the selected candidate and close obsolete PRs. Merging GitOps `staging` is
intended for kind and `main` for EKS, but neither a PR nor a merge configures
Argo CD, grants registry access, syncs a cluster, or proves a rollout. The
production PR does **not** wait for staging approval.

## Local checks

With Node.js, `yq` v4 and `actionlint` installed:

```sh
node --test tests/*.test.cjs
sh tests/build-publish.test.sh
sh tests/propose-secrets.test.sh
sh tests/record-release.test.sh
actionlint -ignore 'unexpected key "queue" for "concurrency" section' \
  .github/workflows/*.yml examples/darkphoton-caller.yml
yq -e '.concurrency.queue == "max"' examples/darkphoton-caller.yml
```

The ignore is needed with actionlint 1.7.12, which predates GitHub's documented
`queue` option; remove it when using a validator that supports the option.
These are offline behavior and syntax checks, not a live publication, IAM,
GitHub App, GitOps, or cluster integration test.
