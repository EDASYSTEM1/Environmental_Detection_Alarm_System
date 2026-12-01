# The two clocks are related through the MMCM. Only the explicit handshake,
# bundled payload, and single-bit image-ready synchronizer cross domains.
# Keep all intra-domain display, storage, and data paths timed.
set video_sync_inputs [get_pins -hier -regexp {.*(ack_sync|req_sync|art_ready_sync)_reg\[0\]/D}]
set_false_path -to $video_sync_inputs
# Loss of MMCM lock asserts only the preset of this two-stage reset bridge.
# Release and all downstream pixel-domain paths still use the pixel clock.
set pixel_reset_presets [get_pins -hier -regexp {.*u_pixel_reset/sync_q_reg\[[01]\]/PRE}]
set_false_path -to $pixel_reset_presets
set video_payload_source [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_video_mailbox/hold_data_reg*}]
set video_payload_dest   [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_video_mailbox/arrived_data_reg*}]
# The sender holds this bus until it receives the synchronized acknowledge.
# Bound every bit to settle within one source cycle, before request capture.
set_max_delay -datapath_only 10.000 -from $video_payload_source -to $video_payload_dest
