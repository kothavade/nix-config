{ inputs, pkgs }:
(pkgs.callPackage "${inputs.comin}/nix/package.nix" { }).overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ../patches/comin-darwin-activation.patch ];
  postPatch = (old.postPatch or "") + ''
    cp ${../patches/comin-darwin-activation_test.go} internal/executor/darwin_activation_test.go
  '';
  doCheck = true;
  checkPhase = ''
    runHook preCheck
    go test ./internal/executor -run '^TestDarwinActivationCompatibility$' -v
    runHook postCheck
  '';
})
