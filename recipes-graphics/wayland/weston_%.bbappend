# Weston's PipeWire backend screencasts to a PipeWire sink. Nothing in an
# EdgeFirst image uses it: the panel is driven through the DRM/KMS backend, and
# clients render with EGL and DMA-BUF.
#
# NXP enables it on every i.MX 8 and i.MX 9 machine (PACKAGECONFIG_PIPEWIRE in
# its weston recipe), and from weston 15.0.1.imx the PACKAGECONFIG gained a
# runtime dependency alongside the build one. That pulls in pipewire and
# wireplumber, and pipewire recommends gstreamer1.0-pipewire, which brings the
# GStreamer core into an image that otherwise ships none.
PACKAGECONFIG:remove = "pipewire"
