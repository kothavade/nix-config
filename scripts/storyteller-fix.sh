# Upstream gave bump-versions.yml an input, right where our branch includes update-nix-deps.yml.
# Keep both.
set -euo pipefail
git checkout --theirs .gitlab-ci.yml
sed -i '/schedule_mode: \$\[\[ inputs.release_schedule \]\]/a\  - local: ".gitlab/ci/update-nix-deps.yml"' .gitlab-ci.yml
[ "$(grep -c update-nix-deps.yml .gitlab-ci.yml)" = 1 ]

# Upstream rewrote the self-hosting page around our pointer to the Nix docs. Put it after their setup.
page=applications/docs/docs/self-hosting.md
git checkout --theirs "$page"
sed -i '/^`docker compose up -d` again to recreate the container with the new image\.$/a\
\
If you use NixOS or nix-darwin, you can also\
[run Storyteller without Docker](./nix.md).' "$page"
[ "$(grep -c 'nix-darwin' "$page")" = 1 ]
