#!/usr/bin/env bash
# Protects the default branch so changes land only through reviewed pull requests:
#   - every PR needs an approving review from a code owner (see .github/CODEOWNERS)
#   - CI ("Build & test") must pass, and the branch must be up to date
#   - no force pushes, no deleting main
#   - repository admins (you) may merge their own PRs without a second reviewer
# Only people with write access can merge at all, and nobody else has it unless you add collaborators.
#
# GitHub only allows this on public repositories, or private ones on a paid plan.
# Run it once after making the repository public: scripts/protect_main.sh
set -euo pipefail

REPO="${1:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
NAME="Protect main"

read -r -d '' BODY <<JSON || true
{
  "name": "$NAME",
  "target": "branch",
  "enforcement": "active",
  "conditions": { "ref_name": { "include": ["~DEFAULT_BRANCH"], "exclude": [] } },
  "bypass_actors": [ { "actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request" } ],
  "rules": [
    { "type": "deletion" },
    { "type": "non_fast_forward" },
    { "type": "pull_request", "parameters": {
        "required_approving_review_count": 1,
        "require_code_owner_review": true,
        "dismiss_stale_reviews_on_push": true,
        "require_last_push_approval": true,
        "required_review_thread_resolution": true } },
    { "type": "required_status_checks", "parameters": {
        "strict_required_status_checks_policy": true,
        "required_status_checks": [ { "context": "Build & test" } ] } }
  ]
}
JSON

EXISTING="$(gh api "repos/$REPO/rulesets" --jq ".[] | select(.name == \"$NAME\") | .id" 2>/dev/null || true)"
if [[ -n "$EXISTING" ]]; then
  echo "$BODY" | gh api -X PUT "repos/$REPO/rulesets/$EXISTING" --input - >/dev/null
  echo "Updated ruleset '$NAME' on $REPO"
else
  echo "$BODY" | gh api -X POST "repos/$REPO/rulesets" --input - >/dev/null
  echo "Created ruleset '$NAME' on $REPO"
fi

# Tidy merged branches automatically.
gh api -X PATCH "repos/$REPO" -f delete_branch_on_merge=true >/dev/null
echo "Done. Check it at https://github.com/$REPO/settings/rules"
