# KVMory 0.5

KVMory keeps your windows where they are when a KVM switch takes your
monitors away. Each monitor you choose mirrors a virtual desktop at that
monitor's exact resolution, so macOS still sees the desktop when the KVM
switches.

Build and sign with `./build.sh`. It signs with your first code-signing
certificate (`security find-identity -v -p codesigning` lists them). Pass a
name to choose one, `./build.sh "Apple Development: Your Name (TEAMID)"`, or
`./build.sh -` to sign ad hoc. The version is `CFBundleShortVersionString` in
`Info.plist`; the app icon is built from `icon.jpeg`.

Run `open KVMory.app`. The first time, KVMory asks which monitors are
connected through the KVM; change this later with **KVM > Choose
Monitors…** while stopped. The numbered preview matches the arrangement of
your external screens. Click a screen or its row to select it, then click
**Save**. Monitors that aren't chosen are left alone, so a
Mac with three external monitors can use KVMory for just the two on the KVM.
With the chosen monitors connected and extended, choose **KVM > Start**,
then wait for **KVM n/n** (for example **KVM 2/2**) before moving windows.

KVMory needs permission to move the windows of the apps on your external
monitors. On macOS 27.3, macOS doesn't prompt for this the first time. Grant
it once in System Settings. Start shows these steps and continues by itself
once access is granted:

1. Choose **KVM > Accessibility Settings…**. It opens Privacy & Security >
   Accessibility > System & App Protection Override.
2. Click **+** below the list. Choose **KVMory** under **Recently Requested**.
   KVMory appears there after it has asked once, for example after you
   choose Start.
3. Click **Override System Protections** and confirm. KVMory can then move
   the windows of any app. Or click **Choose Apps** and add only the apps you
   use on the external monitors. Apps set to **Ask First** get a macOS prompt
   when KVMory needs them.

An ad hoc build is a new app to macOS each time. After rebuilding, select
KVMory in that list, click **−**, and add it again. A build signed with your
certificate keeps the permission across rebuilds; re-add KVMory once after
the first build signed this way.

Start and Stop snapshot visible external windows and restore their positions
on the new active desktops. While at least one monitor is mirrored, KVMory
also notes where those windows are once per second.

macOS remembers a display arrangement for each combination of connected
screens and reapplies it when that combination returns. KVMory saves its own
arrangement for the combinations that include its desktops: all monitors,
some, or none. When the KVM switches, the desktops then stay where they are and
the monitors come back already mirrored. Your arrangement without KVMory is
not changed. If macOS moves a monitor that isn't on the KVM when the others go
away, KVMory puts that monitor back where it was too. macOS learns each
combination the first time it happens while KVMory is running, so the
first switch away and back can still move some
windows. If windows move, even onto the built-in display while the monitors
are away, KVMory puts them back within a few seconds. This excludes
full-screen and minimized windows, inactive Spaces and apps that don't expose
their windows to Accessibility. Check the KVM menu for restoration errors.

The app requires each monitor's original logical
size and pixel dimensions. When you choose Start, macOS first shows the new
desktops as it last saw them, which can briefly move or resize windows; KVMory
then sets the exact resolutions and puts back the windows that were on the
monitors. If a chosen monitor or desktop is unavailable or hasn't reached
its resolution about 10 seconds after Start, KVMory stops instead of
mirroring at a lower resolution. After mirroring has worked once, KVMory
never stops by itself: if a monitor returns
at another resolution, can't be arranged, or the displays are asleep, it keeps
the virtual desktops and says what it's waiting for in the KVM menu. Once the
screens are arranged again, it puts windows back as above. Switch away and
back, then check the screens and window positions.

KVMory logs display changes, the changes it makes and windows it restores to
`KVMory.log` in your temporary folder: `open -e "$TMPDIR/KVMory.log"`.

Each physical monitor mirrors a separate virtual desktop. The app keeps the
desktops alive and looks for the chosen display UUIDs once per second.
Choose **Stop** to release them, including if a monitor's identity changes.
This does not prevent sleep or emulate EDID
in hardware. If CoreGraphics omits an exact mode (such as 5120x2160 at 1x),
KVMory checks WindowServer's extended list and selects it only on the
unmirrored virtual display. These private APIs may change across releases.

`KVMory.app/Contents/MacOS/KVMory --check-layout` checks resolution matching,
startup timeouts and layout recovery offline. `--live-test` changes the
display configuration briefly and checks restoration on Start and Stop;
it does not operate the KVM.

## Spaces on the KVM screens

macOS switches the Space of the display under the pointer, but while a monitor
mirrors a KVMory desktop it finds the monitor, which has no Spaces, and
switches the built-in display instead. Only the Dock can switch Spaces.
With permission to control the Dock, KVMory takes **Control-Left** and
**Control-Right** over a KVM screen, including when another app such as
a mouse utility sends them, and
presses the next Space for that screen in Mission Control. You'll see
Mission Control open briefly. Trackpad swipes and other triggers still switch
the built-in display; KVMory logs these as "the trigger wasn't
Control-arrow".
