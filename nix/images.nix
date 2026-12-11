{
  traefik-hub = {
    imageName = "ghcr.io/traefik/traefik-hub";
    finalImageTag = "v3.21.14";
    imageDigest = "sha256:33056ee89062e9f3feb0a4913df7f967bc752c126b2e1049011c85b93af4ab36";
    hash = "sha256-0pd5ooj44T9tlpgVqslLI2+12sRWqkft78MWuOjFvtU=";
    binary = "traefik-hub";
  };
  traefik = {
    imageName = "docker.io/library/traefik";
    finalImageTag = "v3.8.1";
    imageDigest = "sha256:e7db1d52872c35deece0a5094549bd49ff8f63f940b88b92b9fc6a48a80c729a";
    hash = "sha256-pHnndF+Sd7f+D7RO6RNhHsvHafDOOOUO/s6gL7RaC/8=";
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
