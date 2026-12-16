# meta-edgefirst-phytec

EdgeFirst layer for PHYTEC BSP vendor hardware — the phyBOARD-Pollux and phyBOARD-Libra carriers with phyCORE/phyFLEX i.MX 8M Plus and i.MX 95 FPSC modules, built on PHYTEC's `BSP-Yocto-NXP-i.MX*-PD26.1.y` releases.

Its one layer, `imx/` (collection `edgefirst-phytec-imx`), builds on [`meta-edgefirst`](https://github.com/EdgeFirstAI/meta-edgefirst), which carries the vendor-neutral EdgeFirst recipes, and [`meta-edgefirst-imx`](https://github.com/EdgeFirstAI/meta-edgefirst-imx), which carries the shared i.MX content. It is the PHYTEC counterpart to [`meta-edgefirst-ezurio`](https://github.com/EdgeFirstAI/meta-edgefirst-ezurio) and [`meta-edgefirst-toradex`](https://github.com/EdgeFirstAI/meta-edgefirst-toradex).

## Why this layer exists

Everything here depends on something PHYTEC-specific, so none of it belongs in the vendor-neutral layer:

- **RAUC is the PHYTEC update mechanism.** Torizon updates over SOTA/OSTree and Ezurio has its own path, so the whole RAUC signing and publishing apparatus is used only by this vendor. Bundles are published under `https://repo.edgefirst.ai/phytec/`.
- **The device keyring is switched on the `update` override**, which PHYTEC's `ampliphy-vendor-rauc` / `ampliphy-*-rauc` distros add to `DISTROOVERRIDES`. No other vendor's distro defines it.
- **The bundle bbappends target `phytec-headless-bundle` and `phytec-artifacts-bundle`**, recipes that live in `meta-ampliphy`.

## Contents

| Path | Purpose |
|---|---|
| `imx/recipes-core/rauc/rauc-conf.bbappend` | Installs the EdgeFirst root CA as the RAUC verification keyring, replacing PHYTEC's published development CA. `bbfatal`s rather than falling back. |
| `imx/recipes-images/bundles/edgefirst-rauc-signing.inc` | Selects the signing key, leaf and intermediate for a bundle. Separates what a build *trusts* from what it *signs with*, which is what makes a CA migration possible. |
| `imx/recipes-images/bundles/phytec-{headless,artifacts}-bundle.bbappend` | Applies the above to PHYTEC's two bundle recipes. |
| `imx/recipes-images/packagegroups/packagegroup-edgefirst-phytec.bb` | The EdgeFirst payload of `phytec-headless-image`: the capability groups, the camera stack on i.MX 95 and the Ara-2 runtime. |
| `imx/recipes-kernel/linux/linux-phytec-imx_%.bbappend` | Takes the Neutron driver patches from `meta-edgefirst-imx` on i.MX 95. |
| `scripts/publish-rauc-bundle.sh` | Uploads a bundle, the root certificate and a `latest.json` pointer to S3 behind CloudFront. |

## Setup

Add `imx/` after `meta-edgefirst/foundation`, `meta-edgefirst-imx/imx` and `meta-edgefirst-imx/ara2` in `BBLAYERS`, then point the build at a signing CA in `conf/local.conf`:

```
EDGEFIRST_CERT_PATH = "${HOME}/edgefirst-ca"
```

Generate that CA first if it does not exist:

```
meta-edgefirst/scripts/make-edgefirst-ca.sh ~/edgefirst-ca phytec
```

A build with `DISTRO_FEATURES` containing `rauc` fails if `EDGEFIRST_CERT_PATH` is unset or the material is incomplete, so a deployable image can never be signed by the published development CA by accident.

Keep the signing keys outside every Yocto tree — they are unencrypted PKCS#8, because BitBake signs non-interactively — and keep the root private key offline. A build reads the leaf key plus the intermediate and root *certificates*, never the root key; the root is needed only to issue a new intermediate.

## Cameras and displays

The image ships PHYTEC's own overlay selection unchanged, which enables the LVDS panel and no camera. A camera is not enabled by default because the module and the CSI port it is wired to are per-unit facts, and selecting a sensor overlay with no module attached leaves the pipeline probing hardware that is not there.

Cameras and displays are selected with device-tree overlays. Every overlay PHYTEC ships for these boards is already compiled into the fitImage, so enabling one is a configuration change on the board, not a rebuild. PHYTEC documents the mechanism and the full overlay list per board; follow those pages for any module not covered here:

- i.MX 95: [Device Tree Overlay](https://phytec.github.io/doc-bsp-yocto/bsp/imx9/imx95-fpsc/head.html#device-tree-overlay), [Loading overlays](https://phytec.github.io/doc-bsp-yocto/bsp/imx9/imx95-fpsc/head.html#loading-overlays), [Video](https://phytec.github.io/doc-bsp-yocto/bsp/imx9/imx95-fpsc/head.html#video)
- i.MX 8M Plus: [Device Tree Overlay](https://phytec.github.io/doc-bsp-yocto/bsp/imx8/imx8mp/head.html#device-tree-overlay), [Loading overlays](https://phytec.github.io/doc-bsp-yocto/bsp/imx8/imx8mp/head.html#loading-overlays), [Video](https://phytec.github.io/doc-bsp-yocto/bsp/imx8/imx8mp/head.html#video)

Selection lives in `/boot/overlays.txt`. On a fitImage boot the operative line is `fit_overlay_conf`, a `#`-separated list of fitImage configuration names, each the overlay's name prefixed with `conf-`. The list replaces the selection rather than adding to it, so every overlay the board needs has to appear, the panel included.

To enable a camera, add its overlay — and on i.MX 95 the NEO ISP overlay as well, because without the ISP in the pipeline libcamera falls back to the sensor interface and hands out raw Bayer frames instead of processed ones. For a VM-020 phyCAM-L on CSI1 through the FPD-Link deserializer on port 0, which is the configuration this layer is tested against:

```
fit_overlay_conf=conf-imx95-phyflex-libra-rdk-lvds-ph128800t006-zhc01.dtbo#conf-imx95-phyflex-libra-rdk-neoisp.dtbo#conf-imx95-phyflex-libra-rdk-vm020-fpdlink-port0-csi1.dtbo
```

Then `reboot`, and confirm the camera is there:

```
cam --list
```

It should report the sensor behind the module — `ar0234` for a VM-020 — and the pipeline handler it was claimed by, which on i.MX 95 should be `nxp/neo`. `meta-edgefirst-imx` installs `/etc/libcamera/configuration.yaml` to make that handler win; libcamera otherwise matches `imx8-isi` first and delivers raw Bayer.

An overlay name encodes the module and how it is wired: a phyCAM-L module reaches the SoC through an FPD-Link deserializer and carries `fpdlink-portN`, while a direct-wired phyCAM-M module uses the plain form. **The two release lines order those parts differently, and the i.MX 8M Plus camera overlays omit the carrier name**, so a name cannot be carried across from one board to the other:

| | i.MX 95 | i.MX 8M Plus |
|---|---|---|
| Direct-wired, CSI1 | `imx95-phyflex-libra-rdk-vm020-csi1.dtbo` | `imx8mp-phyflex-vm020-csi1.dtbo` |
| FPD-Link port 0, CSI1 | `imx95-phyflex-libra-rdk-vm020-fpdlink-port0-csi1.dtbo` | `imx8mp-phyflex-vm020-csi1-fpdlink-port0.dtbo` |

Overlays exist for the VM-016, VM-017 and VM-020 modules on either CSI port, direct or through FPD-Link port 0 or 1, and for the VM-024 on either CSI port direct only. The i.MX 8M Plus has no NEO ISP, so it has no `neoisp` overlay.

**An edit to `/boot/overlays.txt` does not survive an update.** The boot partition is a RAUC slot, and `overlays.txt` is part of the boot image a bundle installs, so the file is replaced with the image's copy when the board switches to the updated slot. Re-apply the selection after an update, or build an image that carries it: PHYTEC's `FIT_OVERLAY` on i.MX 95, and `FIT_OVERLAY_CONF` on i.MX 8M Plus, set the shipped contents of `overlays.txt`.

## Layer dependencies

`ampliphy`, `rauc`, `meta-edgefirst`. Compatible with the `walnascar` (i.MX 8M Plus) and `wrynose` (i.MX 95) Yocto series, matching PHYTEC's two PD26.1.y release lines.
