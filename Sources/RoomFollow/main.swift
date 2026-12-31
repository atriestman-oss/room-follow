import AppKit

// Started without an option, this is the app. The options are for bug reports, pictures and tests.

let options = Array(CommandLine.arguments.dropFirst())
switch options.first {
case "--check": MainActor.assumeIsolated { check() }
case "--demo": MainActor.assumeIsolated { Demo().run(options.dropFirst()) }
case "--snapshot" where options.count > 1:
  MainActor.assumeIsolated { snapshot(to: options[1], showing: options.dropFirst(2).first) }
case "--button-test": MainActor.assumeIsolated { ButtonTest().run() }
case OwnMicrophone.guardianOption where options.count > 1: pid_t(options[1]).map(OwnMicrophone.cleanUp)
case let option? where option.hasPrefix("--"):
  print(
    """
    Room Follow moves Claude's voice to the room you are in. Open it without options, or use one of these:

      --check                   what it finds on this Mac, for a bug report. Prints no names.
      --demo                    a made-up Mac, to work on the iPhone app without sound or Claude
      --snapshot <file> [what]  draws the window into a PNG, without showing it. what: call, two, away, picked, new, off, rooms
      --button-test             used by Tests/buttons/run.sh
      --clean-up-after <pid>    used by the app itself, in case it crashes
    """)
  exit(option == "--help" ? 0 : 2)
default:
  if let other = AppDelegate.otherCopy() {
    print("Room Follow is already open.")
    if let url = other.bundleURL { NSWorkspace.shared.open(url) }  // shows its window
    exit(1)
  }
  RoomFollowApp.main()
}
