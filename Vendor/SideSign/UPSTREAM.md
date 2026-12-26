# Vendored SideSign

This directory contains SideSign from https://github.com/SideStore/SideSign at
commit `752d1ef602aa792a432ffa1e71646dc1ecf7363c`.

A local copy is used so iRAM-Plus can include the GrandSlam compatibility
changes without waiting for an upstream package release.

Local changes in `Sources/DeveloperPortal/Authentication.swift`:
- Add `capp: Xcode` to the client-provided data.
- Identify the client with the Xcode application name and bundle identifier.
- Include the GrandSlam app-info, Xcode-version and SRL-number headers used by
  the corresponding isideload authentication implementation.

The original source files retain their upstream copyright headers.
