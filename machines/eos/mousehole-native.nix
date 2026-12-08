{ stdenvNoCC, fetchFromGitHub, bun, nodejs, cacert, makeWrapper, lib }:
let
  rev = "5f1f16a2335028cc0e10e21b01dfccc9ff7dbf3d";
  src = fetchFromGitHub {
    owner = "t-mart";
    repo = "mousehole";
    inherit rev;
    hash = "sha256-CM98Ox4Fz2TFU7xssWcZqSuf7hvjcW2WiU35IEw2Rmk=";
  };
  deps = stdenvNoCC.mkDerivation {
    pname = "mousehole-bun-deps";
    version = "0.5.0";
    inherit src;
    nativeBuildInputs = [ bun cacert ];
    outputHashAlgo = "sha256";
    outputHashMode = "recursive";
    outputHash = "sha256-erzkpVSqsjrHP2twcSiNZBF+tpPfE6oJPic2n16ws3g=";
    dontFixup = true;
    buildPhase = ''
      export HOME="$(mktemp -d)"
      bun install --frozen-lockfile --ignore-scripts --linker hoisted
    '';
    installPhase = "mv node_modules $out";
  };
in
stdenvNoCC.mkDerivation {
  pname = "mousehole-native";
  version = "0.5.0";
  inherit src;
  nativeBuildInputs = [ bun nodejs makeWrapper ];
  postPatch = ''
    substituteInPlace src/backend/server.ts \
      --replace-fail '    port: config.port,' $'    hostname: "127.0.0.1",\n    port: config.port,'
  '';
  buildPhase = ''
    runHook preBuild
    cp -R ${deps} node_modules
    chmod -R u+w node_modules
    export HOME="$(mktemp -d)"
    export PUBLIC_GIT_HASH=${builtins.substring 0 7 rev}
    bun run build
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/mousehole" "$out/bin"
    cp -r src dist package.json node_modules "$out/lib/mousehole/"
    makeWrapper ${lib.getExe bun} "$out/bin/mousehole" \
      --chdir "$out/lib/mousehole" \
      --set NODE_ENV production \
      --set PUBLIC_GIT_HASH ${builtins.substring 0 7 rev} \
      --add-flags 'run src/index.ts'
    runHook postInstall
  '';
  meta.mainProgram = "mousehole";
}
