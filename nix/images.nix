{
  traefik-hub = {
    imageName = "ghcr.io/traefik/traefik-hub";
    finalImageTag = "v3.21.15";
    imageDigest = "sha256:985915253b149e3d44b55633abb8c666b9c964f5fd55f473ff8aad9305eb1e12";
    hash = "sha256-pJIQbO2OxFPSBSC4doz3666M9A/VFqWp2NYXpS5HGlU=";
    binary = "traefik-hub";
  };
  traefik = {
    imageName = "docker.io/library/traefik";
    finalImageTag = "v3.8.2";
    imageDigest = "sha256:2726607832a1f9475c4b011547ccc27bba3d29bca70841696e46fd3f3cdaf267";
    hash = "sha256-8AM2mGWhmdlM6g2ex5vkRmAYVHhJRABQuVu4bTW2I7Q=";
    binary = "usr/local/bin/traefik";
  };
  git-sync = {
    imageName = "registry.k8s.io/git-sync/git-sync";
    finalImageTag = "v4.8.1";
    imageDigest = "sha256:6eabb33faf08810811756f364a8e2ec9a3a2622363352e469f7bef78cc2294f5";
    hash = "sha256-eG375p1qmUZojB8SHwePMaIxK0G+CHv7uem/lVB9anc=";
    binary = "git-sync";
  };
}
