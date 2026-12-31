# Upstream gave bump-versions.yml an input, right where our branch includes update-nix-deps.yml.
# Keep both.
set -euo pipefail
git checkout --theirs .gitlab-ci.yml
sed -i '/schedule_mode: \$\[\[ inputs.release_schedule \]\]/a\  - local: ".gitlab/ci/update-nix-deps.yml"' .gitlab-ci.yml
[ "$(grep -c update-nix-deps.yml .gitlab-ci.yml)" = 1 ]
