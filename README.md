Shell file for development purpose, if you want to add something raise a PR


| Script | What it does | Configure it |
|---|---|---|
| `nginx-proxy-manager.sh` | Reverse proxies, static sites and SSL on nginx | Menu option 26: every setting with its current value, use case and example |
| `renew-certificate.sh` | Automatic SSL renewal through cron | Menu option 7 or `--configure` |
| `git.sh` | Update a branch in the background, undo commits | Menu, or `--help` |
| `kill_port.sh` | See and free ports | `-h` |
| `mongodb-replica-create.sh` | MongoDB replica set in Docker | Asks for each setting; `-y` skips the questions |
| `adb_reverse.sh` | Reach local servers from Android devices | `-h` |
| `run-npm-script.sh` | Pick and run a package.json script | `3 --watch` passes arguments, `PM=pnpm` changes the package manager |

To offer another nginx setting, add one line to `nginx_catalog` in `nginx-proxy-manager.sh`, then run the check:

```bash
docker run --rm -v "$PWD":/w:ro nginx:stable bash /w/test-nginx-config.sh
```
