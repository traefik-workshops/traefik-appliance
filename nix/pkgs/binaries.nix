{
  lib,
  dockerTools,
  runCommand,
  jq,
}:
let
  images = import ../images.nix;
  pull =
    image:
    dockerTools.pullImage {
      inherit (image)
        imageName
        imageDigest
        hash
        finalImageTag
        ;
      os = "linux";
      arch = "amd64";
    };
  extract = name: image: ''
    mkdir -p ${name}/root
    tar -xf ${pull image} -C ${name}
    for layer in $(jq -r '.[0].Layers[]' ${name}/manifest.json); do
      member=$(tar -tf "${name}/$layer" | grep -xE '(\./)?${image.binary}' || true)
      if [ -n "$member" ]; then
        tar -xf "${name}/$layer" -C ${name}/root "$member"
      fi
    done
    install -Dm755 ${name}/root/${image.binary} $out/bin/${name}
  '';
in
runCommand "appliance-binaries" { nativeBuildInputs = [ jq ]; } (
  lib.concatStrings (lib.mapAttrsToList extract images)
)
