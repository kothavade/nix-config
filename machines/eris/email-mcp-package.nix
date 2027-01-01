# email-mcp (https://github.com/codefuturist/email-mcp), built from source.
#
# Nothing updates it automatically. To do it: read what changed upstream, set the new commit and date,
# empty both hashes, and build. Nix stops twice, each time printing one of the right hashes:
#   nix build --impure --expr '(builtins.getFlake "nixpkgs").legacyPackages.${builtins.currentSystem}.callPackage ./machines/eris/email-mcp-package.nix { }'
{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchPnpmDeps,
  makeBinaryWrapper,
  nodejs_24,
  nodejs-slim_24,
  pnpm_12,
  pnpmBuildHook,
  pnpmConfigHook,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "email-mcp";
  version = "0.6.0-unstable-2026-10-16";

  src = fetchFromGitHub {
    owner = "codefuturist";
    repo = "email-mcp";
    # Not the 0.6.0 release, which answers one HTTP request and then fails. Upstream's container
    # images of 0.6.0 are built from this commit too.
    rev = "7d31cd5eac8788bd69237c18e3ee1e1fe2816ab7";
    hash = "sha256-yRmR/ufbFR5Phv2UoF8SG8zgkYR0dw6exBI/EzWSyLI=";
  };

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_12;
    fetcherVersion = 5;
    hash = "sha256-UZEZJB9SFTZ7f6+EemjZJx9ZLrSC4yW9FBaKwxFsmlM=";
  };

  nativeBuildInputs = [
    makeBinaryWrapper
    nodejs_24
    pnpm_12
    pnpmBuildHook
    pnpmConfigHook
  ];

  installPhase = ''
    runHook preInstall

    # Not `pnpm prune`, which goes online since pnpm 12.
    rm -r node_modules
    pnpm install --prod --offline --frozen-lockfile --ignore-scripts
    mkdir -p $out/lib/email-mcp
    cp -r dist node_modules package.json $out/lib/email-mcp
    makeWrapper ${lib.getExe nodejs-slim_24} $out/bin/email-mcp \
      --add-flags $out/lib/email-mcp/dist/main.js \
      --set NODE_ENV production

    runHook postInstall
  '';

  # Only helper scripts that never run. Left alone, they don't pull a shell into the sandbox.
  dontPatchShebangs = true;

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test "$($out/bin/email-mcp --version)" = 0.6.0
    runHook postInstallCheck
  '';

  meta = {
    description = "MCP server for IMAP and SMTP mail";
    homepage = "https://github.com/codefuturist/email-mcp";
    license = lib.licenses.lgpl3Plus;
    mainProgram = "email-mcp";
  };
})
