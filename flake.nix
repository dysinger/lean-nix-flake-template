# Copyright 2026 Department of Code LLC.
# SPDX-License-Identifier: AGPL-3.0-or-later

{
  description = "demo — a minimal verified Lean 4 library template";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    treefmt-nix.url = "github:numtide/treefmt-nix";

    # **The Lean 4 toolchain's version is pinned here, as a flake input, and
    # nixpkgs supplies only the *derivation*.** Two measured reasons:
    #
    # 1. `pkgs.lean4` pins us to nixpkgs' *packaging* schedule, not the compiler's.
    #    Measured 2026-12-02: `v4.36.0` was released 2026-11-16, and no nixpkgs branch
    #    (`nixos-unstable`, `nixpkgs-unstable`, `master`) packaged it — while
    #    `nixos-unstable`'s own snapshot had already moved 2026-11-03 → 2026-12-01 and
    #    still shipped `4.35.0`.
    # 2. The lean4 repo's own flake is **not** usable as a dependency: it exposes
    #    `devShells` only (measured: `attrNames outputs` → `[ "devShells" ]`), and it
    #    carries `nixpkgs-old`/`nixpkgs-older` (nixos-19.03, nixos-18.03) inputs so it
    #    can build release tarballs against glibc 2.26/2.27. Those are none of our
    #    business and we would inherit them for nothing.
    #
    # So the input supplies `src` and `flake.nix` below hands it to nixpkgs' own
    # `lean4` derivation via `overrideAttrs` — the same shape `../xeno` uses for
    # `codec2`. **No `rev`, `sha256` or `fetchFromGitHub` appears in this file**: the
    # pin is the ref below, and the immutable rev+hash live in `flake.lock` where
    # `nix flake update lean4` maintains them.
    #
    # To move: change the ref, run `nix flake update lean4`, then the gates.
    lean4.url = "github:leanprover/lean4/v4.36.0";
    # The Lean flake's `nixpkgs` input is only used by its devShells, which we do not
    # consume; following ours keeps a single nixpkgs in the store either way.
    lean4.inputs.nixpkgs.follows = "nixpkgs";
    # **`nixpkgs-old` / `nixpkgs-older` are Lean's, not ours.** They are nixos-19.03 and
    # nixos-18.03, there so *their* release job can build tarballs against glibc
    # 2.26/2.27 for old Linux. We never touch a Lean dist tarball, so both are pointed
    # at our own `nixpkgs`: that keeps them out of the store and out of the lock's
    # fetch graph, while still satisfying the input Lean's flake declares (which we
    # cannot remove from *their* flake, only redirect from ours).
    lean4.inputs.nixpkgs-old.follows = "nixpkgs";
    lean4.inputs.nixpkgs-older.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      treefmt-nix,
      lean4,
      ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs { inherit system; };

        # **The Lean 4 toolchain: nixpkgs' derivation, built from the pinned source.**
        # `lean4` (the output argument) is the flake input above — a source tree whose
        # immutable rev and hash `flake.lock` records. Taking `pkgs.lean4`'s
        # derivation keeps the build inputs (gmp, libuv, cctools, the `cadical` pin)
        # correct for this nixpkgs, so only the version and the source move.
        #
        # `version` is a *label* here, not the pin: the pin is `lean4`'s ref in
        # `inputs` above and its locked rev below. It is kept in step with that ref
        # because the string is what appears in the derivation name and in
        # `lean --version`'s banner — a stale label would be a sentence that disagrees
        # with the compiler, which is the defect class this repo records most often.
        #
        # **`v4.36.0` also needs cadical handed to CMake explicitly.** Its
        # `CMakeLists.txt` takes `CADICAL`, `CADICAL_LIB` and `CADICAL_INCLUDE_DIR`,
        # and when they are absent it falls through to `FetchContent`, which
        # `git clone`s `arminbiere/cadical` **at build time** — measured, in the
        # sandbox: `fatal: unable to access 'https://github.com/arminbiere/cadical/'`.
        # nixpkgs' 4.35.0 derivation passes the binary on `PATH` only, which was enough
        # for the older `find_program` path. So the three flags are supplied from
        # nixpkgs' own `cadical` (`lib` output for the static archive, `dev` for the
        # header) rather than re-fetched.

        # The cadical pin nixpkgs' own `lean4` derivation uses, named once here so the
        # three CMake flags below and the derivation's own build input cannot drift
        # apart. **2.1.3, not nixpkgs' default 3.0.1** — see `cmakeFlags` below.
        cadical' = pkgs.cadical.override { version = "2.1.3"; };

        lean4' = pkgs.lean4.overrideAttrs (o: {
          version = "4.36.0";
          src = lean4;
          # **cadical must be the 2.1.x line, not nixpkgs' default 3.0.1.** These
          # flags must point at the *same* `cadical'` the 4.35 derivation pins
          # (`cadical.override { version = "2.1.3"; }`), not bare `pkgs.cadical`.
          # Measured, and it is the failure the first attempt hit:
          #   src/runtime/cadical.cpp:172: no member named 'reserve' in 'CaDiCaL::Solver'
          # Lean's own comment beside that call says why:
          #   "`reserve` was renamed to `resize` (with unchanged semantics) in CaDiCaL 2.2."
          # so Lean 4.36.0 requires cadical <= 2.1.x, and 3.0.1 cannot link against it.
          cmakeFlags = (o.cmakeFlags or [ ]) ++ [
            (pkgs.lib.cmakeFeature "CADICAL" "${cadical'}/bin/cadical")
            (pkgs.lib.cmakeFeature "CADICAL_LIB" "${cadical'.lib}/lib/libcadical.a")
            (pkgs.lib.cmakeFeature "CADICAL_INCLUDE_DIR" "${cadical'.dev}/include")
          ];
        });

        # Lean package: the `default.nix` native derivation + proof check.
        _pkg = import ./default.nix {
          lean4 = lean4';
          inherit (pkgs) lib;
          inherit (pkgs) stdenv;
        };

        treefmtModule = treefmt-nix.lib.evalModule pkgs ./treefmt.nix;
      in
      {
        # The default target builds the native library (`lake build` → `.olean`).
        packages.default = _pkg.native;
        packages.native = _pkg.native;
        # The packaged command-line executable (Example.Count.CLI.main).
        packages.cli = _pkg.cli;

        # `nix run .#cli` — the same entry point the `cli` package wraps.
        apps.default = flake-utils.lib.mkApp { drv = _pkg.cli; };
        apps.cli = flake-utils.lib.mkApp { drv = _pkg.cli; };

        # Lean proof validation: the same `lake build`, no `sorry` (the gate).
        checks.lean = _pkg.check;
        # Formatting check (treefmt).
        checks.formatting = treefmtModule.config.build.check self;

        formatter = treefmtModule.config.build.wrapper;

        devShells.default = pkgs.mkShellNoCC {
          name = "demo";
          packages = [
            _pkg.lean4 # lean, lake, leanc, and the Lean 4 LSP (lean --server)
            pkgs.stdenv.cc # the Nix clang wrapper (provides cc/clang/c++ with libc++)
            pkgs.elan # toolchain manager
            pkgs.git
          ];
          shellHook = ''
            echo "demo dev shell — lean $(lean --version | head -1 | awk '{print $2}')"
            # Activate the repo's pre-commit hook (runs `nix fmt` and fails if
            # staged files would be reformatted). Stored under .githooks/.
            git config core.hooksPath "$PWD/.githooks"
          '';
        };
      }
    )
    // {
      # Nix flake template (`nix flake init -t .`). The path is the repository
      # root: `init` copies flake.nix, default.nix, lakefile.lean, Example/,
      # and the prose/config files directly.
      templates.default = {
        path = ./.;
        description = "Minimal verified Lean 4 library: lean_lib proof gate + a CLI executable";
        welcomeText = ''
          # Lean 4 verified project template

          A minimal verified Lean 4 library (one `lean_lib` + a `cli`
          executable) with a Nix flake exposing native/check/cli targets.

          Create a new project (see the README):

          1. nix flake init -t github:dysinger/lean-nix-flake-template
          2. rename `demo`/`Example` (see "Renaming" in the README)
          3. nix build .#native .#cli

          - Dev loop:   nix develop && lake build
          - Run the CLI: nix run .#cli
        '';
      };
    };
}
