# Pangolin for Noctalia

See your Pangolin tunnel status in the Noctalia bar. Click the Pangolin icon to check which sites are online, how they connect, and which routes the tunnel uses.

The launcher searches private resources by hostname or label. For example, type `/pg ssh git` and select a match to start an SSH session. Use `/pg open git` to open the same resource in your browser.

## Install

You'll need Noctalia Shell with support for plugin API 43, plus `pangolin` and `xdg-open` on Noctalia's `PATH`. The Nix package contains only the plugin.

Clone [bovf/noctalia-pangolin](https://github.com/bovf/noctalia-pangolin) or the [Codeberg mirror](https://codeberg.org/bovfbovf/noctalia-pangolin) and open the repository root. GitLab CI mirrors the protected `main` branch to both sites. With Noctalia running, choose one method below. The source path must point to the parent of `pangolin/`.

### Local checkout

```sh
noctalia msg plugins source add pangolin path "$PWD"
noctalia msg plugins enable bovf/pangolin
```

### Nix flake

On `x86_64-linux` or `aarch64-linux`, build the default package and register its output:

```sh
nix build .
noctalia msg plugins source add pangolin path "$PWD/result"
noctalia msg plugins enable bovf/pangolin
```

Keep the `result` symlink in place while you use this source.

## Connect

Add `bovf/pangolin:bar` in Noctalia Settings, or open the panel without the widget:

```sh
noctalia msg panel-toggle bovf/pangolin:panel
```

For a **standalone CLI tunnel**, run `pangolin login` and use the panel switch to connect or disconnect. The plugin uses `pkexec` by default. Changes in the Config tab take effect on the next CLI connection.

If the **Pangolin Linux desktop daemon** already manages the tunnel, the panel shows **Desktop Client**. You can still inspect peers and routes. Use the desktop app to disconnect. The **Open Client** button launches it when `pangolin-client` is on your `PATH`.

See the [plugin guide](pangolin/README.md) for launcher commands, settings, privilege options, and IPC syntax.

## Development and tests

Use the local checkout source to reload Luau edits automatically. From the repository root, run:

```sh
noctalia plugins lint ./pangolin
nix develop -c bash tests/run.sh
nix flake check
```

The tests use a mock Noctalia host. `nix flake check` runs them alongside Luau compilation and the repository's policy checks. For linting, `nix run .#lint` wraps the same `noctalia` command and requires it on `PATH`.
