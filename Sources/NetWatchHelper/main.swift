import Foundation

// The firewall helper. launchd starts it as root at boot and keeps it running, whether or not the app is open.
guard geteuid() == 0 else {
    print("NetWatchHelper is started by launchd. Install it from NetWatch, Settings, Firewall.")
    exit(1)
}
let helper = try HelperServer()
helper.start()
dispatchMain()
