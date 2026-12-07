{
  lib,
  stdenv,
  buildGoModule,
  go_1_27,
  odin,
  raylib,
  makeBinaryWrapper,
  removeReferencesTo,
}:
let
  # VERSION at the repository root is the one source of the number (docs/development.md#version).
  version = lib.trim (builtins.readFile ../VERSION);

  # nixpkgs has no buildGo127Module, so the builder takes the same Go as the dev shell. The module's tests
  # need fixtures/ outside the module and YGGDRA_OLDER_GO, and they run in the full check; the flake check
  # `package` runs the built analyzer against a golden snapshot instead.
  analyzer = (buildGoModule.override { go = go_1_27; }) {
    pname = "yggdra-go-analyzer";
    inherit version;
    src = lib.fileset.toSource {
      root = ../plugins/go-analyzer;
      fileset = lib.fileset.fileFilter (
        f: f.hasExt "go" || f.name == "go.mod" || f.name == "go.sum"
      ) ../plugins/go-analyzer;
    };
    vendorHash = "sha256-NmxUUcZ8bpTl6n1R/pD4h3pIEQYq7GVs82NlMVbq0fk=";
    env.CGO_ENABLED = "0";
    ldflags = [
      "-s"
      "-w"
    ];
    doCheck = false;
  };
in
stdenv.mkDerivation {
  pname = "yggdra";
  inherit version;

  # A filtered source, so that a change to the documents, to the theme of the user guide, or to the analyzer
  # does not rebuild Dear ImGui and yggdra.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../VERSION
      ../core
      (lib.fileset.difference ../third_party ../third_party/hextra)
    ];
  };

  strictDeps = true;
  nativeBuildInputs = [
    odin
    makeBinaryWrapper
    removeReferencesTo
  ];
  buildInputs = [ raylib ];

  # Odin stores the absolute path of every source file of its core library in the program. That would pull
  # Odin and clang, about 2.5 GB, into the closure, so the paths are removed and a leak fails the build.
  disallowedReferences = [ odin ];

  buildPhase = ''
    runHook preBuild

    sh ${./check-raylib-binding.sh} ${odin}/share/vendor/raylib/raylib.odin ${raylib.version}
    sh third_party/build-imgui.sh
    # Odin links the Dear ImGui archive as `-L/ -l:"<absolute path>"`, and the purity filter of the ld and cc
    # wrappers drops `-L/` in a Nix build (badPath), so the archive would not be found. The variable is
    # set for this command only.
    NIX_ENFORCE_PURITY=0 odin build core/yggdra -out:yggdra -vet -strict-style

    runHook postBuild
  '';

  # yggdra looks for go-analyzer next to its own real path, and never on PATH, so neither program is in
  # $out/bin: the wrapper there starts the program in libexec. The analyzer runs the first go command on
  # PATH, and the wrapper appends the pinned Go, so it is the fallback when the user has none, and a go
  # command of the user earlier on PATH wins.
  installPhase = ''
    runHook preInstall

    install -Dm755 yggdra $out/libexec/yggdra/yggdra
    install -Dm755 ${analyzer}/bin/go-analyzer $out/libexec/yggdra/go-analyzer
    makeBinaryWrapper $out/libexec/yggdra/yggdra $out/bin/yggdra \
      --suffix PATH : ${lib.makeBinPath [ go_1_27 ]}

    runHook postInstall
  '';

  postFixup = ''
    remove-references-to -t ${odin} $out/libexec/yggdra/yggdra
  '';

  passthru = {
    go-analyzer = analyzer;
  };

  meta = {
    description = "Native viewer of the architecture of Go modules";
    homepage = "https://github.com/shutx-net/yggdra";
    license = lib.licenses.mit;
    mainProgram = "yggdra";
    # build-imgui.sh builds for these two only, and only x86_64-linux is built and run.
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
