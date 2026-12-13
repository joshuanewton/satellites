# Find out why a screen is slow

## The problem

An agent reports "the settings screen feels slow" or "the app hangs on
launch". Without numbers, nobody can tell whether a fix helped, and agents
cannot click in the Instruments app.

## What to do

Agents profile with `xcrun xctrace` on their own disposable simulator, and
report numbers before and after the fix.

1. Build the app, boot the simulator, then install and launch the app.
2. Drive the app to the slow screen.
3. **Attach** to the running app and record.
4. Export the data as XML and read it.

## Example numbers

This is what worked and what did not on a simulator, with one Xcode version.
Newer versions can differ:

| | Result |
|---|---|
| Time Profiler, call trees, hang data | worked, with function names and source lines |
| Recording with `--launch` | the trace did not symbolicate |
| Recording with `--attach` after launch | worked |
| SwiftUI template | failed: "Hitches is not supported on this platform" |

Raw recordings stay in the user temp folder after a run, at 1-4 GB each.
`satellites cleanup` reports the `instruments*.ktrace` files there once they
have been idle for an hour, and deletes none of them unless you list that
folder. Record into one folder of its own (`~/Traces` below). To have old
recordings cleared, list that folder in `CLEANUP_TRACE_ROOTS`: the cleanup
report then offers each recording there once nothing in it has changed for
7 days, and the
[automatic cleanup](07-storage-cleanup.md#keep-your-disk-from-filling-up),
in act mode, moves it into a quarantine folder and removes it for good a
day later. A recording that you saved in the Instruments app counts too, so
keep the recordings that you want to keep in another folder.

## How to set it up

```sh
# 1. Build, then boot the job's own simulator (job-sim hands it over shut down),
#    install the app and launch it. -configuration Debug fixes the product path.
xcodebuild build -scheme MyApp -configuration Debug \
  -destination "platform=iOS Simulator,id=$SIM_UDID" -derivedDataPath ~/.derived/myapp
xcrun simctl bootstatus "$SIM_UDID" -b    # boots it if needed; returns when it is ready
xcrun simctl install "$SIM_UDID" ~/.derived/myapp/Build/Products/Debug-iphonesimulator/MyApp.app
xcrun simctl launch "$SIM_UDID" com.example.MyApp

# 2. Drive the app to the slow screen (UI test, deep link, or by hand).

# 3. Attach and record for 20 seconds, into a folder for recordings.
mkdir -p ~/Traces
xcrun xctrace record --template 'Time Profiler' --device "$SIM_UDID" \
  --attach MyApp --time-limit 20s --output ~/Traces/slow-screen.trace

# 4. List the tables, then export the one you need.
xcrun xctrace export --input ~/Traces/slow-screen.trace --toc > toc.xml
xcrun xctrace export --input ~/Traces/slow-screen.trace \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > time-profile.xml
```

Look in `toc.xml` for the table names that your Xcode version records (for
example, a hangs table). `xcrun xctrace help` lists the commands of your
version; newer versions add more.

Give agents this brief: "Profile with `xctrace` on your own simulator. Build,
boot and launch first, then use `--attach`. Drive the app to the slow screen
before you record. Report simulator numbers from before and after the fix."

## Pitfalls

- **Simulator numbers are not device numbers.** A debug build on a simulator
  on a busy Mac is slower in some places and faster in others. Compare before
  and after on the same setup, and say so in the report.
- **Use `--attach` and the Time Profiler template**, as the table above
  shows. For SwiftUI hitches, profile on a device.
- **Never point the profiler at your own simulator.** Use the job's UDID.
