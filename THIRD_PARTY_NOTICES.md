# Third-Party Notices, Upstream Attribution, and Community Guidelines

`tuic-turbo` distributes modular `.patch` series, build scripts, and prebuilt binaries targeting **TUIC v2.1.0-turbo**. It is a community-respectful patch distribution built directly on top of the upstream projects below — never a replacement or misrepresentation of their original work.

## Upstream Authors & Components

| Component | Upstream Authors / Maintainers | Pinned Version / Commit | License |
| :--- | :--- | :--- | :--- |
| **TUIC Protocol & Original Rust Project** | [`EAimTY`](https://github.com/EAimTY) | Original TUIC v5 design & codebase | `GPL-3.0-or-later` |
| **tuic (`tuic-server`)** | [`Itsusinn/tuic`](https://github.com/Itsusinn/tuic) | `v2.1.0` (`d1f0ca833dd77f2036063d6761870773a79f3b4c`) | `GPL-3.0-or-later` (`GPL-3.0`) |
| **wind (`wind-core`, `wind-quic`, `wind-tuic`)** | [`rust-proxy/wind`](https://github.com/rust-proxy/wind) | `5ca876ae0e96ba2efc3cc2fe7b0d7d7daafb0966` | `AGPL-3.0-or-later` (`AGPL-3.0`) |
| **quiche (`quiche`, `tokio-quiche`)** | [`rust-proxy/quiche`](https://github.com/rust-proxy/quiche) (fork of [`cloudflare/quiche`](https://github.com/cloudflare/quiche)) | `4a75e1e0781812cec88aa4d0dd300d2b13546448` | `BSD-2-Clause` |

## Community Etiquette

- **Clear Attribution**: All foundational protocol, TLS/ECH, masquerade, and QUIC/BoringSSL transport capabilities belong to the upstream authors listed above. `tuic-turbo` only contributes the modular cross-ocean patches under `patches/` and automation tooling under `scripts/`.
- **Issue Routing**: Please verify whether an issue reproduces on unpatched upstream commits before opening upstream tickets. Issues specific to `v2.1.0-turbo` builds or `[backend.quiche.turbo]` behavior belong in `Annn305/tuic-turbo`.
- **Upstreaming Welcome**: General bug fixes in this patchset (such as `bbr_exit_recovery()` and `LegacyRecovery::recent_lost`) are provided transparently as isolated `.patch` files for easy review or upstream adoption.

## Copyleft & Combined Work Compliance

1. **Repository & Binary License (`AGPL-3.0`)**:
   - `rust-proxy/wind` (`wind-core`, `wind-quic`, `wind-tuic`, etc.) is licensed under **GNU Affero General Public License v3.0 (`AGPL-3.0`)**.
   - `Itsusinn/tuic` (`tuic-server`) is licensed under **GNU General Public License v3.0 (`GPL-3.0`)**, which is compatible with `AGPL-3.0` for combined works under Section 13 of both licenses.
   - `rust-proxy/quiche` is licensed under **BSD 2-Clause (`BSD-2-Clause`)**, a permissive license compatible with `AGPL-3.0` and `GPL-3.0` (preserving its copyright notice and disclaimer).
   - Accordingly, the combined work and any compiled `tuic-server` binary built by this repository are distributed under the terms of **`AGPL-3.0`** (see [`LICENSE`](LICENSE)).

2. **Patch & Corresponding Source Distribution**:
   - Modifications to `quiche`, `wind`, and `tuic` are maintained as transparent, auditable `.patch` files under `patches/` and applied deterministically against the exact upstream commit hashes listed above via `scripts/apply_patches.py`.
   - Every release binary published through GitHub Releases corresponds directly to a tagged commit of this repository containing the complete patch series, build scripts, and CI workflow definitions needed to reproduce the full **Corresponding Source** (AGPL-3.0 Section 1 / Section 13).
   - Anyone receiving a binary or interacting with a modified `tuic-server` instance over a computer network can obtain the full Corresponding Source by cloning the pinned upstream commits above and applying `patches/{quiche,wind,tuic}/*.patch` from this repository.

3. **Additional Build-Time Dependencies**:
   - When built with `--features jemallocator`, `tikv-jemallocator` / `jemalloc` (`MIT OR Apache-2.0`) is linked into the server binary.
   - All other Rust crate dependencies fetched by Cargo retain their respective open-source licenses as declared in the upstream `Cargo.lock` manifests.
