# How Traefik reads the dynamic directory, and why the appliance file comes first

Date: 2026-12-11.

## Task

The appliance writes the middleware `appliance` and the router
`appliance-revision` into the dynamic directory of each snapshot. The author of
the Git configuration must not replace them. A review found ways to make these
names in a form that the checks of the appliance do not see.

## What Traefik does

Source: `pkg/provider/file/file.go` and `pkg/provider/merge.go` of Traefik
v3.8.0. Traefik v3.7.20 has the same code.

- `collectFileConfigs` reads the directory with `os.ReadDir`, which sorts the
  names in byte order. It goes into each subdirectory at the position of the
  subdirectory, and it does not go into a symbolic link.
- `isFileSupported` and `decodeConfiguration` use
  `strings.ToLower(filepath.Ext(name))`. The extension is the text after the
  last dot, so Traefik reads `.yaml` as a YAML file.
- Traefik parses each file as a Go template.
- `provider.Merge` with `ResourceStrategySkipDuplicates` keeps the first
  definition of a name and logs the next ones.

## What did not work

The checks look for the reserved names in each dynamic file. These forms passed
the checks:

- A template, for example `appli{{/* */}}ance:`. The text check cannot run the
  template.
- A file with the name `.yaml`. Python gives no suffix for it.
- A key with the tag `!!binary`. PyYAML gives bytes, and Traefik gives text.
- A key such as `middlewareſ`. Go folds `ſ` (U+017F) to `s`, and Python does not.

The file of the appliance was in `dynamic/_appliance/`. A file such as
`dynamic/0-own.yaml` sorts before it, so its definition of `appliance` won. The
`config` VM test showed this with the old name: the probe did not show the
revision, and the appliance refused the commit.

## The fix

- The file of the appliance is in `dynamic/!appliance/`. The appliance refuses
  each name in `dynamic/` that sorts before it in byte order. Thus the file of
  the appliance is the first file that Traefik reads, and its names win.
- The checks read an extension as Traefik does.
- The checks refuse a key that is not ASCII text, in the static file and in the
  dynamic files.
- The text check of templates stays as a second check.

## If the problem occurs again

After an update of Traefik, examine `collectFileConfigs` and `provider.Merge`.
If Traefik merges the files in another order, or if it removes a name that two
files define, the order of the names does not protect the appliance file. The
subtest `appliance-file-first` of the `config` VM test then fails.
