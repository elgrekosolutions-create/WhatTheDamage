# Releases

One folder per released version, created by `release.bat`:

```
releases/<version>/
  WhatTheDamage-<version>.zip   <- upload this to CurseForge / Wago (top-level folder: WhatTheDamage/)
  CHANGELOG.md                   <- paste into the CurseForge "changelog" field
  manifest.txt                   <- version, build id, git commit, file list
```

Release folders are committed so every shipped build can be found and re-uploaded. Never edit or
overwrite one: bump `## Version:` in the .toc and release again.
