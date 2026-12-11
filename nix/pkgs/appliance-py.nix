{
  lib,
  python3Packages,
  age,
  sops,
}:
let
  root = ../..;
in
python3Packages.buildPythonApplication {
  pname = "appliance";
  version = "0.1.0";
  pyproject = true;
  src = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions [
      (root + "/pyproject.toml")
      (lib.fileset.fileFilter (f: !(lib.hasSuffix ".pyc" f.name)) (root + "/src"))
      (lib.fileset.maybeMissing (root + "/schema"))
    ];
  };
  postPatch = ''
    if [ -d schema ]; then cp schema/*.json src/appliance/; fi
  '';
  build-system = [ python3Packages.setuptools ];
  dependencies = with python3Packages; [
    pyyaml
    jsonschema
  ];
  # The tests make throwaway age keys and SOPS files with the real programs.
  nativeCheckInputs = [
    python3Packages.pytestCheckHook
    age
    sops
  ];
}
