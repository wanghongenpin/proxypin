# CodeForge 11.7.1

This directory contains the library sources, font assets and license from the
`code_forge` 11.7.1 release on pub.dev.

The local patch gives the editor widget ownership of the highlighter used by
both the renderer and minimap. A palette change refreshes the shared highlighter
and editor decorations while preserving the widget and its editing state.
The editor and minimap request highlighting for visible rows and share a cache
that retains both viewports. Palette changes also preserve the cached width of
long lines when the font size and family stay the same.
`test/code_forge_lifecycle_test.dart` exercises the change through ProxyPin.
