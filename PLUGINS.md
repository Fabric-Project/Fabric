# Fabric Plugin Development Guide

Fabric plugins provide `Node` subclasses through the same registration path used by Fabric's built-in nodes.

Fabric's core nodes are supplied by an embedded plugin implementation compiled into the Fabric framework. This keeps Swift Package integration zero-config: clients only depend on the `Fabric` product, and `NodeRegistry` transparently loads the embedded core plugin before any external bundles.

External plugins are `.fabricplugin` bundles loaded after the embedded core plugin.

## Bundle Layout

```text
MyPlugin.fabricplugin/
  Contents/
    Info.plist
    MacOS/
      MyPlugin
    Resources/
```

## Build Setup

A plugin links the `Fabric` package product but must not embed it: in the plugin target's *Frameworks and Libraries*, set `Fabric` to **Do Not Embed**. The host application already has `Fabric.framework` loaded, and the plugin binds to it at load time.

Xcode still copies the resource bundles of every package Fabric depends on (`Fabric_Fabric.bundle`, `Satin_Satin.bundle`, `mlx-swift_Cmlx.bundle`, …) into the plugin, and embeds Fabric's `Syphon.framework` and `HapInAVFoundation.framework`. The host ships all of these, and Fabric only ever loads the host's copies, so in the plugin they are about 20 MB of dead weight. Fabric provides `scripts/strip-fabric-plugin-payload.sh` to remove them.

1. Set **User Script Sandboxing** (`ENABLE_USER_SCRIPT_SANDBOXING`) to **No** for the plugin target, so the script can remove items from the built product.
2. Add a **Run Script** build phase as the last phase of the plugin target, with *Based on dependency analysis* unchecked:

   ```sh
   FABRIC_SOURCE_DIR="${FABRIC_SOURCE_DIR:-${BUILD_DIR%/Build/*}/SourcePackages/checkouts/Fabric}"
   "${FABRIC_SOURCE_DIR}/scripts/strip-fabric-plugin-payload.sh"
   ```

   This finds the copy of Fabric Xcode checked out for a package added by URL, in regular builds and archives alike.
3. If Fabric is added as a local package instead, add a user-defined `FABRIC_SOURCE_DIR` build setting to the plugin target pointing at your Fabric folder, for example `${PROJECT_DIR}/../Fabric`.

Xcode signs the bundle after the last build phase, so the signature covers the stripped bundle.

The script removes only the items it names, so the plugin's own resources, including resource bundles from the plugin's own package dependencies, are left alone. If a plugin needs to keep one of the named items, list it in a `FABRIC_PLUGIN_KEEP` build setting, separated by spaces, e.g. `mlx-swift_Cmlx.bundle`. It refuses any bundle that is not a `.fabricplugin`, since a host application needs everything it would remove.

The script can also be run on a built plugin by hand. A built plugin is already signed, and stripping it invalidates that signature, so re-sign it afterwards:

```sh
scripts/strip-fabric-plugin-payload.sh path/to/MyPlugin.fabricplugin
codesign --force --sign <identity> path/to/MyPlugin.fabricplugin
```

## Info.plist Keys

Required:

- `CFBundleIdentifier`: unique plugin identifier.
- `CFBundleName`: bundle name.
- `FabricPluginAPIVersion`: integer API version. Current value is `1`.
- `FabricPluginNodeClasses`: fully qualified Swift node class names, or provide `NSPrincipalClass` with `FabricPlugin.additionalNodeClasses()`.

Optional:

- `FabricPluginDisplayName`
- `FabricPluginAuthor`
- `FabricPluginDescription`
- `CFBundleShortVersionString`
- `NSPrincipalClass`
- `SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks` — see [Updates](#updates)

Example:

```xml
<key>FabricPluginAPIVersion</key>
<integer>1</integer>
<key>FabricPluginNodeClasses</key>
<array>
    <string>MyPlugin.MyCustomNode</string>
</array>
```

## Updates

A plugin can opt in to updates through [Sparkle](https://sparkle-project.org), using Sparkle's own Info.plist keys:

- `SUFeedURL` (required): the plugin's appcast. Must be `https`.
- `SUPublicEDKey` (required): the EdDSA public key the plugin's updates are signed with.
- `SUEnableAutomaticChecks` (optional).

A plugin with only one of the two required keys, or a non-https feed, is not opted in. Fabric exposes the values as `PluginInfo.updateFeedURL`, `updatePublicEDKey` and `automaticallyChecksForUpdates`, and does nothing else with them, so each host chooses its own update mechanism.

Fabric Editor keeps a Sparkle updater for each opted-in plugin, with the plugin bundle as Sparkle's host bundle:

- The appcast is compared against the **plugin's own** `CFBundleVersion`, not the editor's or Fabric's. Each plugin versions independently, and the plugin author is responsible for only publishing builds that load in current Fabric (matching `FabricPluginAPIVersion`).
- Updates download in the background and install when the editor quits, because loaded plugin code cannot be unloaded. Installing from a manual check relaunches the editor, which goes through the usual document save prompts.
- **Check for Plugin Updates…** in the app menu checks every opted-in plugin. Each plugin shows its own result.
- Plugins inside the application's own `Contents/PlugIns/` never self-update. They update with the application, and changing the app bundle would break its signature. Copies that lost to a higher-precedence copy are not loaded, so they are not updated either.

Plugins must not embed Sparkle. The host provides it.

A standard appcast item, where `sparkle:version` is the plugin's `CFBundleVersion`:

```xml
<item>
    <title>MyPlugin 1.1</title>
    <sparkle:version>12</sparkle:version>
    <sparkle:shortVersionString>1.1</sparkle:shortVersionString>
    <enclosure url="https://example.com/MyPlugin-1.1.zip"
               sparkle:edSignature="…"
               length="123456"
               type="application/octet-stream"/>
</item>
```

## Signing

Fabric Editor is built with the hardened runtime and `com.apple.security.cs.disable-library-validation`, so it loads plugins signed by any Team ID. Plugins should still be signed and notarized.

## Lifecycle

Plugins may define a principal class:

```swift
import Fabric

public final class PluginMain: NSObject, FabricPlugin
{
    public static func pluginDidLoad(bundle: Bundle) {}
    public static func pluginWillUnload() {}
    public static func additionalNodeClasses() -> [Node.Type] { [] }
}
```

## Discovery

`NodeRegistry` transparently asks `PluginLoader` to load plugins on first use. The embedded core plugin is always loaded first.

Fabric searches, in this order:

- `Fabric.app/Contents/PlugIns/`
- `~/Library/Application Support/Fabric/Plugins/`
- `/Library/Application Support/Fabric/Plugins/` on macOS

## Precedence

**Search order is precedence.** The first bundle found to declare a given plugin identifier wins; later bundles declaring the same identifier are ignored, logged, and *not* treated as errors.

This is what lets an application embed a plugin in its own `Contents/PlugIns/` *and* install a copy in the user's plugin folder for other Fabric hosts to share. Inside that application the embedded copy wins; every other host loads the installed one. Both apps work, and neither has to know what the other did.

## Loading Errors

Plugin loading is non-fatal. One bundle's failure costs that bundle only — Fabric records the error in `NodeRegistry.pluginLoadErrors` for a host to surface, and continues with the remaining bundles. This matters in a shared plugin folder: a stale or malformed bundle must not take down the plugins behind it in the search order, including the host's own.

Errors are represented for missing bundles, bundle load failures, missing identifiers, unsupported API versions, missing node declarations, missing classes, non-node classes, principal-class failures, and duplicate node names.

A plugin whose node names collide with already-registered ones is rejected as a whole, so a bundle cannot partially register.

The embedded core plugin is fatal to useful operation if it fails to register, but the failure is still represented in `NodeRegistry.pluginLoadErrors` so callers can surface it in UI.

## Reading and Writing Streams in Kernels

A stream's count may be one a GPU pass wrote (`GPUStreamCount.gpu`): a draw record beside the stream's capacity, the number of elements its buffers hold. Draws and kernels read that record directly, with no CPU check in between. Read and write streams in your kernels through `StreamKernel`, as Fabric's own nodes do, and counts stay inside their buffers without any checks of your own:

- **In the kernel source:** put `StreamKernel.preamble` after `using namespace metal;`, declare the inputs with `StreamKernel.inputsStruct(named:fields:)`, take them with `StreamKernel.inputParameters(_:firstBuffer:)` and fill them with `StreamKernel.inputsInitializer(structName:fields:)`.
- **When encoding:** bind the inputs' streams (`GPUStream.anyStream`) with `StreamKernel.bind(streams:encoder:firstBuffer:placeholder:layouts:)`.
- **Reading:** each input's `count()` is its valid count, a GPU-written one clamped to its capacity, and `read(id)` gives zero past it. Streams read together combine their counts by `FabricCountRule` (on the CPU, `GPUStreamCount.combined`): the longest wins, and a shorter stream repeats its last element (`fabricRepeatLast`).
- **Writing a count:** call `fabricWriteCount(record, min(count, capacity))` into a buffer of `DrawArguments.recordLength` bytes, and publish it as `.gpu(DrawArguments(buffer:offset:), capacity:)`. The capacity is the one place you clamp: it is the number of elements you allocated.
