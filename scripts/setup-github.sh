#!/usr/bin/env bash
# Cấu hình GitHub cho product-gitops. Chạy trên máy đã `gh auth login` bằng tài khoản chủ repo.
#   bash scripts/setup-github.sh [github-user-TV2 github-user-TV3 ...]
# Làm 3 việc:
#   1. Mời thành viên (quyền write) vào product-gitops và product-web.
#   2. Tạo deploy key có quyền ghi product-gitops, lưu private key vào secret GITOPS_DEPLOY_KEY của product-web.
#   3. Ruleset cho main: bắt buộc PR + 1 approve + Code Owner (overlays/production -> Release Manager).
#      Chỉ deploy key (CI) được push thẳng, để bot cập nhật overlays/staging.
set -euo pipefail

OWNER="${OWNER:-huynhhoang124}"
GITOPS="$OWNER/product-gitops"
WEB="$OWNER/product-web"

for user in "$@"; do
  for repo in "$GITOPS" "$WEB"; do
    gh api -X PUT "repos/$repo/collaborators/$user" -f permission=push >/dev/null
    echo "Đã mời $user vào $repo"
  done
done

if gh api "repos/$GITOPS/keys" --jq '.[].title' | grep -qx ci-product-web; then
  echo "Deploy key ci-product-web đã có, bỏ qua"
else
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  ssh-keygen -q -t ed25519 -N "" -C "ci@product-web" -f "$tmp/key"
  gh repo deploy-key add "$tmp/key.pub" -R "$GITOPS" --allow-write -t ci-product-web
  gh secret set GITOPS_DEPLOY_KEY -R "$WEB" < "$tmp/key"
  echo "Đã tạo deploy key và secret GITOPS_DEPLOY_KEY trong $WEB"
fi

if gh api "repos/$GITOPS/rulesets" --jq '.[].name' | grep -qx protect-main; then
  echo "Ruleset protect-main đã có, bỏ qua"
else
  gh api -X POST "repos/$GITOPS/rulesets" --input - <<'EOF'
{
  "name": "protect-main",
  "target": "branch",
  "enforcement": "active",
  "conditions": { "ref_name": { "include": ["~DEFAULT_BRANCH"], "exclude": [] } },
  "bypass_actors": [ { "actor_id": null, "actor_type": "DeployKey", "bypass_mode": "always" } ],
  "rules": [
    { "type": "deletion" },
    { "type": "non_fast_forward" },
    { "type": "pull_request", "parameters": {
        "required_approving_review_count": 1,
        "require_code_owner_review": true,
        "dismiss_stale_reviews_on_push": true,
        "require_last_push_approval": false,
        "required_review_thread_resolution": false
    } }
  ]
}
EOF
  echo "Đã tạo ruleset protect-main cho $GITOPS"
fi
