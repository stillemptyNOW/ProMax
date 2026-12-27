package io.github.stillemptynow.promax

// Keep the timestamp run beside the preceding word rather than letting it
// become a lone second line when the body has space to reflow. Preserve all
// original message characters and formatting ranges; change only the
// generated spacer before the indivisible timestamp/check placeholder.
internal const val OLED_STAMP_JOINER = "\u00A0\u00A0"
