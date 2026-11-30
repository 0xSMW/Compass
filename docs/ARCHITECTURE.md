# Compass architecture (brief for flow agents)

Native iOS 18+ app, SwiftUI, Swift 5 language mode (Swift 6 compiler). Design source of truth:
`design/compass-v3/` (boards, `source/tools/kit.css`, `source/boards/spec.html`, renders).

## Folder map

```
project.yml                     XcodeGen spec (CI generates Compass.xcodeproj; never commit it)
Packages/CompassCore/           Pure Swift, Linux-buildable. `swift test` runs here.
  Sources/CompassCore/
    Models.swift                Goal, GoalPart, PartSymbol, Day, DayKey, Intention, Step, Note,
                                Reflection, TimeOfDay, Rhythm (07:00/21:00), Settings, CompassSnapshot
    DayEngine.swift             DayPhase / MorningPlan / EveningKind: phase from clock + history
    History.swift               DayMark (moved/missed/empty), HistoryWeek, HistoryBuilder, GoalMarker
    Store.swift                 Store protocol, InMemoryStore, JSONFileStore (schema check, quarantine)
    SaveQueue.swift             SaveQueue (the app's store writes off the main actor), WipeLedger
    SaveBackgroundGuard.swift   SaveBackgroundGuard: one background task while the save queue has work
                                and the app isn't active
    Sync.swift                  SyncEnvelope, SnapshotMerger (per-item updatedAt, wipe generations, E5)
    SyncLocal.swift             DeviceIdentity (E5 labels), LocalEdits (stamping), AudioSyncPlan
    SyncApply.swift             SyncApply.plan (the coordinator's decision), StoreReload, widget merge,
                                audio tombstone pruning
    Backup.swift                BackupRestoring, BackupReader (waits for iCloud placeholders), R3 reasons
    Services.swift              AudioRecorder, SpeechTranscriber, CloudAssist protocols (+ errors)
    VoiceRules.swift            what blocks a take, failure mapping, screen awake, recognition language
    Fakes.swift                 FakeAudioRecorder, FakeSpeechTranscriber, FakeCloudAssist (deterministic)
    ScreenID.swift              Flow + ScreenID (all 66 board states), captions, design render names
    Fixtures.swift              Board copy, history, SystemConditions, ScreenFixture, fixture(for:)
    TypingLayout.swift          Keyboard-state arithmetic (field line budget, sheet lift, Today's field
                                lines) and TextEntryRules (only a lone Return submits; pasted lines join)
  Tests/CompassCoreTests/       DayEngine, Store, History, Fixture tests
Compass/
  App/                          CompassApp + RootView, AppModel, LaunchOptions      (shared)
  Navigation/                   ScreenRegistry (ID → flow)                         (shared)
  DesignSystem/
    Tokens/                     Colors, Typography, Metrics (Space/Radius/ControlSize/IconSize/Motion),
                                Icons (also compiled into the widget)
    Icons.xcassets              34 template SVG icons "icon-<id>" from symbols.html (scripts/gen_icons.py)
    Layout/                     Regions (ScreenMetrics, Region, .region()), FlowScreen, TodayScaffold
    Components/                 CompassText, CompassTextEditor, Buttons, Voice, Navigation, Controls,
                                StepCard (+ Feedback, CompassSheet, confirm / part-picker sheets)
  Features/<Flow>/              ONE FOLDER PER FLOW, owned by that flow's agent
    Onboarding/OnboardingScreens.swift   A1–A8, R1–R3
    Morning/MorningScreens.swift         B1–B8
    Today/TodayScreens.swift             C1–C11b
    Evening/EveningScreens.swift         D1–D8
    History/HistoryScreens.swift         E1–E6
    Return/ReturnScreens.swift           F1–F3
    Goal/GoalScreens.swift               G1–G3
    Settings/SettingsScreens.swift       H1–H2
    System/SystemScreens.swift           I1–I6
  Resources/                    Fonts (Inter Tight 400/500/600, IBM Plex Mono 400/500 + OFL), Assets, click.wav
CompassWidget/                  WidgetKit extension: TodayStepWidget + CompleteStepIntent (interactive)
Shared/                         SharedStorage (App Group JSON file), compiled into app and widget
CompassTests/                   App-target unit tests (hosted, `@testable import Compass`): AppModel save path, store
CompassUITests/                 ScreenshotTests: launches every ScreenID, saves <ID>.png; fails if `screen-<ID>` is missing
renders/ios/<ID>.png            Screenshots committed by CI (390×844, compare to design renders)
```

## Saving: one path

`AppModel.snapshot` is `private(set)`. Change it only with `mutate { snapshot in … }`, the helpers built
on it (`updateToday`, `updateDay(_:_:)`, `updateSettings`, `setGoal`, …) or `commit(_:origin:)` for a
whole snapshot (restore, sync merge with `.remote`, the widget's copy). Every change queues a store write
(below), tells sync (`.local` only) and, once the write is on disk, reloads the widget timelines
(`SnapshotEffects`, spied in `CompassTests`).
`deleteEverything()` clears the store and reloads the widget; sync hears about a wipe through
`LiveSync.wipeEverywhere`. There is no other save call: never call `store.save` from a feature.

`commit` stamps `.local` changes (`LocalEdits`): every changed item gets `updatedAt`, new notes and
reflections get this install's `deviceID` and model. That is what sync merges on, item by item; restores
commit as `.restored` (synced, not stamped). `commit` then keeps the snapshot exactly as the store file
reads back (`JSONFileStore.asStored`): files hold dates in whole seconds, and sync compares this device's
dates with every other device's decoded ones. An evening entry's `createdAt` is its identity (E5, and the
id of the note a set-aside entry becomes), so an entry held as 21:00:00.7 here and read as 21:00:00
everywhere else made a resolved conflict come back on both devices with the words kept twice
(`SyncRound8Tests`). The round trip covers only what changed (`asStored(_:against:)`): days equal to the
held snapshot's day under the same key are already in that form and are kept, the rest (changed days,
goal, past goals, settings) goes through one encode and decode. A full round trip costs about as much
as the store write itself and grows with the history (25 ms at a year of heavy days, 76 ms at three, on
the main actor); this costs about a millisecond and gives the same snapshot (`StoredFormTests`, over
every fixture and random edits with fractional dates). The same pass over the days answers the rest of
`commit` (`JSONFileStore.storedChange`): whether anything changed at all (the no-op check, which
used to compare the whole history again) and which days did, so `save` reports to `AudioTombstoneLog`
only the recordings of the changed days and the goals (the rest were noted with the snapshot that held
them, and the log only ever adds) instead of collecting every recording in the history on each commit.
`StoredFormTests` checks both answers and the noted set against the full computation over random edits.
The test initializer converts the snapshot it is given, so the model never holds a date the file couldn't.

**Why the round trip, and not whole seconds at the source.** Making every date whole seconds where it is
made would let the stored form hold without any round trip, but it can't be shown complete, so
`asStored` stays. Dates reach the snapshot, the envelope and the state file from places the model's
clock doesn't cover: the widget's process stamps a completion with its own `Date()` (`Store.setStepDone`,
read back through the file, so already whole seconds, but nothing enforces it); `SyncCoordinator` dates
`lastLocalChange` (the envelope's `savedAt`) and merges with `Date()`; `VoiceStorage.delete` records
audio tombstones at `Date()` (`AudioTombstoneLog.record`); the live recorder dates each take with
`Date()` (`Recording.createdAt`); `Backup`'s and the unit tests' clocks are injected
(`AppModel(now:)`), and fixtures and tests build fractional dates on purpose. Any one new `Date()` that
reaches the snapshot would silently bring the duplicated evening entry (`SyncRound8Tests`) back, where
the round trip of what changed catches every source, including ones added later, for about a millisecond.
The on-disk format stays ISO-8601 without fractions either way, so other builds' envelopes decode. Deleting a recording goes through `VoiceStorage.delete`,
which leaves an audio tombstone so the file leaves iCloud and every device. Only recordings the
snapshot refers to are uploaded or downloaded.

**The store write runs off the main actor (`SaveQueue`, CompassCore).** `commit` changes `snapshot` at once
(it stays the source of truth; the UI never waits for the disk) and hands a copy to `model.saves`, a serial
worker that owns every write to the store file. Writes stay in order; snapshots queued while one is being
written are coalesced, so only the newest is written next, and the newest is always written. Each write's
outcome comes back to the main actor in order (`AppModel.drainSaves`): it sets `saveFailed` and
`lastSavedAt`, takes in a widget change the write found in the file, and reloads the widget, which is why
the widget only ever reloads after the file it reads was written. Per commit the main actor now spends
about 1 ms at a year of heavy days and 4 ms at three (stamping, the stored form of what changed, the
no-op check and the enqueue), where the synchronous write took 30 ms and 107 ms. Taking the no-op
check and the recordings from the stored-form pass cut the preparation from about 2.5 ms to 1.2–1.8 ms
at a year and from 7–10 ms to 3 ms at three (Linux, release, the same heavy days); about half of what is
left is `LocalEdits.stamp`. The worker's write
costs an encode and an atomic write (15 ms and 68 ms); the decode is skipped while nobody else has
written the file (below). `CompassTests` call `model.flushSaves()` (wait for the worker, apply what came
back) before they look at the store.

A save that fails (full disk) sets `model.saveFailed` when its outcome comes back: Today's notes row says
so in I4's words (`SystemSaveNotice`), memory keeps everything, and the save is retried on the next change
and when the app becomes active (`reloadFromStore` → `SaveQueue.retryOrCheck`, on the worker). A retry on
becoming active that goes through reloads the widget and tells sync (`SaveOutcome.caughtUp`,
`SnapshotEffects.storeCaughtUp`), which writes its state at once so a wipe held
back while the store didn't hold the snapshot (below) is recorded then, not at the next change or merge.
The store file is shared with the widget's process: `JSONFileStore` coordinates reads, writes, the
launch-time copy of an unreadable file and Delete everything (`NSFileCoordinator`, always on the URL the
coordinator hands back). The widget changes it with one coordinated read-modify-write (`Store.update`), and
so does each of the app's writes (`Store.write`, which also returns the file's stamp read under the same
coordination). Inside that step the app takes the file's changes only when its modification date is
newer than the app's last successful write or read (`StoreReload.shouldRead`), never while a save has
failed, and then only what the widget can change (a step's completion, `takingWidgetChanges`). A stale
file is never adopted as a local edit, so it can't record notes and steps as deleted. A change taken in
is reported to the main actor and carried into every write queued before the model applied it, so a write
already in the queue never drops the widget's completion. In memory it counts as this phone's change: the
model takes it in and tells sync (`didChangeLocally`, so `lastLocalChange` moves and a push follows), the
same as a change found on becoming active. It is not committed again: the file already holds it, and the
widget stamped it (`completionChangedAt`, which `LocalEdits.stamp` keeps), so nothing is re-written and
nothing loops (`testAWidgetCompletionTakenInDuringAWriteTellsSyncOnce`).

**The decode is skipped when the file is the one this app last wrote or read.** The worker remembers the
file's stamp (modification date, size and file number: `StoreStamp`) right after its own write, read under
the same coordination. If the stamp is unchanged at the next write, nobody wrote in between, so what is on
disk is what the app wrote, `shouldRead` would be false and the read could only be thrown away: the write
encodes memory and replaces the file without reading it. Only the app and its widget write this file (the
App Group container is local; other devices' copies are separate envelope files in iCloud Drive), every
write is atomic and coordinated, and an atomic replace gives a new file number and modification date, so
the widget's write always changes the stamp, even within the same second. A changed stamp is decoded
only when the change would be taken (`shouldRead`): after a failed write, or for a file that isn't
newer, what is read would be thrown away, so the write only checks the file's schema header (about a
tenth of a decode; `Store.write`'s `refuseNewer`) and still refuses a file from a newer Compass, as the
read would have; a damaged file is replaced, as before. The stamp read at launch seeds
it, so a launch that reads the file never decodes it again until the widget writes. That stamp is read
before the file (`JSONFileStore.loadAtLaunch`, which also gives `lastSavedAt`): a widget write landing
between the two reads then changes the stamp and is taken in on becoming active or by the first save,
instead of being taken for what memory holds and overwritten.

**Ordering around the queue.** Sync writes `sync-state.json` on the same worker
(`SaveQueue.afterWrites`, below), so state writes stay in order behind the store writes queued before
them and never block the main actor. Delete everything drops writes not yet started and waits for the one
in progress (`SaveQueue.discardPendingWrites` / `replacingContents`, a short wait on the main actor for a
rare action) before the eraser and `deleteEverything` remove the file, so no queued write puts it back.
While the queue has work and the app is not active, one background task keeps the app running
(`SaveBackgroundGuard`, CompassCore, wired to UIKit in `SystemServices`). It begins when the app enters
the background with writes queued, or when the queue goes from idle to busy while the app is not active
(`SaveQueue.setActivity`): an evening summary or transcript arriving, a sync pull, a notification action.
It ends when the queue reports idle and still is idle on the main actor, or when iOS's time runs out (the
expiration handler ends it). Only one is held at a time, each is ended exactly once, and none begins while
the app is active. The begin/end-once rules (one task, ended on release or expiration, an expiration
during `begin` ending it at once) are `BackgroundTaskHolder` (CompassCore), which sync's pushes and pulls
use too (`BackgroundWork`, below). `willTerminate` waits for the queue (`flushSaves`). `waitUntilIdle`
covers work any thread queued before the call: the worker is started under the same lock that marks it
running, so a write queued from another thread just as the worker was being started is already on the
worker's queue when the wait's `queue.sync` lands behind it (`SaveQueueTests` stresses it). A write is
never half-done on disk (each replaces the file atomically), so what can be lost is bounded: if the app crashes, or iOS ends it after the
background time ran out, the commits made since the last finished write are lost (on a crash, at most
one write's duration), and a merge among them is pulled again at the next launch. The launch read stays
synchronous.

## Sync (iCloud)

`SyncCoordinator` (app) writes this device's `SyncEnvelope` to iCloud Drive and merges everyone's with
`SnapshotMerger` (Core). Everything it decides is in Core and tested without iCloud:

- **Per item.** Each note, step, reflection, intention and goal carries `updatedAt`; the later version
  wins whichever envelope was saved later. A step's completion merges on its own stamp
  (`completionChangedAt`), so a title or part edit made later elsewhere never reopens it. Completing or
  undoing (in the app, `LocalEdits`, or the widget, `Store.setStepDone`) stamps only
  `completionChangedAt` and leaves `updatedAt` alone, so a completion never undoes a title edit made
  elsewhere either. Where one "last touched" time is needed (against a day or item tombstone),
  `Step.lastTouched` is the later of the two.
- **Settings.** The rhythm and the cloud-help switch sync, each on its own stamp (`rhythmUpdatedAt`,
  `cloudAssistUpdatedAt`). The reminders switch, the input preference and the I3 time-zone pin are
  `Settings.DeviceLocal`: they stay in the local store (so screens and the widget read them as before),
  never stamp anything when changed, and every merge, and every restore, keeps this device's values.
- **Deletions.** Days leave a `DayTombstone`, notes and steps an `ItemTombstone` on their day, recordings
  an `AudioTombstone`. Audio tombstones are written only for recordings a saved snapshot used (a
  discarded take never travelled) and are dropped after 90 days.
- **Delete everything** is a generation boundary (`wipedAt`): every envelope keeps only what was created
  after it (`keepingOnly(createdSince:)`). A day that only holds a morning skip made after the wipe
  (`morningSkippedAt`, or the day's date for older data) or only deletions made after it is kept. Such a
  snapshot still counts as blank (`isBlank`: no goal and no day with an intention, step, note or evening
  entry): a remote wipe erases it, and the entry screen is Welcome, not a goal-less Today.
- **The wipe filter applies once per device.** A device carries a wipe out when it first hears of it, and
  from then on its envelope carries that `wipedAt`. The merge filters only envelopes that don't carry the
  newest wipe yet (`SnapshotMerger.applyingWipe`); one that does is taken whole, because everything in it
  was made after its device carried the wipe out or survived that filter. So a device whose clock is
  slow keeps what the user makes after starting over, even when its clock dates that before the wipe
  (`SyncRound7Tests`, X1 and X2). Recordings follow: `ICloudDrive.purgeAudio` never removes a file the
  merged snapshot uses, whatever its file dates. It runs only when that merge read every envelope in
  `Devices/` (`AudioSyncPlan.mayPurge`, checked against a fresh listing just before the purge): while
  another device's envelope is still an iCloud placeholder (or unreadable, or arrived after the read), the
  recordings it uses aren't in the merged snapshot and would be deleted for everyone. The pull after it
  lands purges with full knowledge (`AudioPurgeTests`).
- **Pushing in the background.** Going to the background pushes at once (`didEnterBackground` →
  `pushNow`). The push (the check for a newer wipe, the envelope write, then the audio upload) runs on
  the `io` queue, so a push started while the app is not active holds a UIKit background task until it is
  done, and a pull in flight holds one until its merge is applied (its store write is then the save
  queue's, `SaveBackgroundGuard`). `BackgroundWork` (CompassCore) counts what is in flight: one task for
  all of it, begun when work starts while the app is not active or the app leaves with work in flight,
  ended when the last piece finishes or iOS's time runs out, each exactly once (`BackgroundWorkTests`).
  The envelope is written before the audio upload, so the small file lands first if the time runs out.
- **When a wipe is dated.** `wipeEverywhere` stamps the wipe at the latest of the device's clock, one
  second after the newest wipe it knows, and one second after the newest stamp on anything it deletes
  (`SyncEnvelope.wipeDate`, `CompassSnapshot.newestStamp`). With clocks that agree that is simply now.
  Otherwise a wipe dated by a slow clock would leave things another device stamped later, and they would
  come back from that device's envelope (X3), and a wipe dated before an earlier one would lose to it.
  The date is a whole second, rounded up: every file holds it without fractions, so the wiping device
  holds in memory the value the other devices read, and the exemption above holds for their envelopes
  in the same process too (F1), whether the encoder truncates or rounds.
  The two rules only work together: a later stamp alone erases more of what a slow device makes next.
  `SyncRound4Tests` fuzzes wipes with clocks up to 30 minutes apart and checks that no goal set on a
  device that had carried out the newest wipe is lost and nothing the wiping device held survives.
- **The state file never runs ahead of the store.** The exemption trusts the wipe an envelope carries, and
  after a relaunch a device builds its envelope from two files: the store (snapshot) and
  `sync-state.json` (wipe). When a merge carries out a new wipe the coordinator commits the filtered
  snapshot first and writes the state after: `saveState` queues the state write on the model's save worker
  behind that store write (`SaveQueue.afterWrites`), which runs it once the write is done and tells it
  whether the store holds the newest snapshot queued before it. If that write failed (or was dropped) the
  state file keeps the wipe it had (`WipeRecord.toSave` through `WipeLedger`, every
  `SyncCoordinator.saveState`), so a crash or a failed save never leaves the pre-wipe snapshot under a
  state that says the wipe was carried out (F2). The ledger remembers what it wrote as on disk only once
  the state write went through: `SyncState.save()` throws when the file wasn't written (full disk), and
  `WipeLedger.record` takes the write as a throwing closure and leaves the ledger as it was if it throws,
  so the next state write records the wipe again instead of trusting a file that never got it
  (`WipeLedgerTests`). Memory
  keeps the new wipe: the model holds the filtered snapshot, and that is what it pushes. The next state
  write after a successful save records it: a local change, a merge, or a failed save that goes through
  on a retry (`SyncCoordinator.storeCaughtUp`).
- **This device's envelope as its file reads.** `SyncCoordinator.envelope()` builds the envelope
  `asStored`, so its `savedAt`, tombstones and wipe compare with other devices' decoded ones on equal
  terms (two saves in the same second order the same way on every device). The model's snapshot is
  already in that form, so only the rest makes the round trip (`asStored(_:snapshotIsStored:)`); every
  push and pull used to encode and decode the whole history again.
- **`SyncApply.plan`** turns what was read into one action: erase (a remote wipe with nothing made here
  since), adopt the survivors and reopen the entry screen (a remote wipe with local survivors), adopt
  the merge (staying on any onboarding screen), put a fresh goal back on top (below), or keep.
- **Starting fresh over a backup.** A1 asks once when iCloud holds data: "Restore" (R1, the only way R1
  restores) or "Start a new goal". Sync never resets an onboarding draft. A backup merged mid-onboarding
  is simply there when A7 finishes, and `setGoal` ends its goal (a past goal here, so the new goal wins
  every merge). If onboarding finishes first, its goal is marked (`SyncState.freshGoalID`) and the merge
  that would demote it instead ends the backup's goal and keeps the new one and its settings, as if the
  backup had been merged first. The history stays in both orders.
- **Two current goals.** When a merge meets two current goals that neither device knew about, the
  earlier-created one stays current and the newcomer becomes a past goal marked `demotedByMerge`. That
  marker means "a merge put it there, nobody ended it": only a goal a device ended itself (in its past
  goals without the marker) is retired for good, and the candidates for current are every device's
  current goal that no device retired. So if the old phone merges the new device's fresh goal before the
  new device has put it back on top, the old phone's demotion doesn't outvote the promotion, and both
  devices settle on the fresh goal (tested for every order of pushes and reads, `SyncRound3Tests`).
  Setting a new goal on a device clears the marker on its past goals (it moved on knowingly) and dates
  the end of each replaced one at the new goal's `createdAt`, so its `endedAt` comes from this device's
  clock rather than the clock of the device the merge copied it from. An achieved goal keeps its
  achievement time, and a goal a user ended never carries the marker.
- **A goal nobody ended always has a holder.** If every device's current goal was retired elsewhere
  (two new devices beside an old one, or offline goal changes on two devices), the newest goal marked
  `demotedByMerge` that no device retired comes back as current (`SnapshotMerger.orphan`), instead of
  every device settling on no current goal. `SyncRound4Tests` fuzzes two and three devices (push, full
  and partial pulls, set goal, achieve, delete everything) and checks that every run settles, converges,
  loses no goal, has a current goal whenever any goal was not ended by a user, and shows every goal a
  user achieved on any device as achieved on every device.
- **Achieved stays achieved.** The app has no un-achieve, so when two copies of one goal differ, an
  achieved copy wins over any other (`SnapshotMerger.pickGoal`), including one a merge also demoted and
  one another device ended as replaced because it set the next goal before the achievement synced. The
  goal keeps the achievement's `endedAt`; the merge stays order-independent (achieved, then ended by a
  user, then the later `versionTime`). Promoting a fresh goal keeps an achievement made elsewhere too.
  Between two copies users ended as replaced, the earlier end stands: one device replaced the goal, and
  the other may only have restamped a copy a merge gave it when it set its own next goal later.
- **Which fresh goal may come back.** `SyncApply.promoting` uses the merge's own order, `(createdAt, id)`,
  strictly: dates are saved as ISO-8601 without fractions, so two new devices finishing onboarding in the
  same second tie on `createdAt`, and only the one the merge put below the other comes back (otherwise
  each promotes its own and both end the other's). It also skips the promotion when another device holds
  the merged current goal and has the fresh goal in its past goals, unmarked, ended no later than that
  current goal was made (`replacedKnowingly`, both times from that device's clock): the user replaced or
  achieved the fresh goal there and set this one, so it stands even when a slow clock dates it before the
  fresh goal. That holds too when the device first received the fresh goal through a merge, because
  setting the new goal restamps the fresh goal's end with the same clock (above; `SyncRound6Tests`). A
  device that ended the fresh goal only by promoting its own never matches (its current goal is then
  newer than the fresh one), so two new devices beside an old one still settle on the newest fresh goal
  (`testR9_twoNewDevicesBesideAnOldOneKeepACurrentGoal`). `SyncRound5Tests` and `SyncRound6Tests` hold
  the named cases.
- **Known limit: a clock stepping backwards.** If one device's clock steps backwards between two of its
  own goal changes (it ends the fresh goal, then its clock is set back before the user sets the next
  goal), the stored times look the same as a promotion `replacedKnowingly` must allow, and no timestamp
  rule can tell the two apart. The fresh goal then comes back on top, and the devices can settle with no
  current goal (nothing is lost; the user sets a goal again). A review fuzz with clocks up to 30 minutes
  apart that sometimes jump hit this in about 12 of 60,000 runs. Telling them apart would take recording
  which device ended a goal.
- **Known limit: a device that hasn't heard of a wipe.** What a device makes before it hears of a wipe
  is judged by its own clock alone: kept if that dates it after the wipe, erased if before. Nothing else
  says which side of the wipe it falls on. With "Set Automatically" on, iOS clocks agree to about a second
  and this never shows; it takes a manually set clock that is off by more than the time between the wipe
  and the other device's change. The wipe can also be dated later than the wiping device's clock (above),
  if something it deletes was stamped by a fast clock, which widens that window by as much.
- **Merging is order-independent but not associative.** The same set of envelopes merges to the same
  snapshot in any order. Merging pairwise in a different grouping can give a different result: merging
  two arbitrary envelopes first and then the rest differed from merging all of them at once in 3,778 of
  40,000 random cases. Devices never rely on grouping: each pass merges the full set of envelopes it can
  read (its own and every other device's), and every device-level fuzz settles with all devices agreeing.
- **The fresh-goal marker expires.** `freshGoalID` guards sync passes until one promotes the fresh goal
  or reads another device's envelope holding a goal (current or past), and lapses seven days after the
  goal was made (`SyncApply.freshGoalLifetime`), whichever comes first. An envelope with no goals (an
  install that hasn't onboarded, which still writes one) doesn't use it up, so the old phone's file
  arriving one pass later still loses to the fresh goal. On a single-device account an old device that
  shows up months later is merged by the ordinary rule (the earlier goal stays current).
- **Envelope format.** `SyncEnvelope.currentFormat` is 2 and every reader accepts formats up to its own.
  No build has shipped, so the `demotedByMerge` rules didn't bump it; bump the format whenever merge
  semantics change after release.

## Platform services (live path only)

- Cloud help: `HTTPCloudAssist` (Core), https only, contract in `docs/CLOUD_ASSIST.md`. No endpoint in repo
  builds, so `model.cloudHelpConfigured` is false and A7/H1 say "Not set up"; use `model.cloudHelpOn`, not
  `settings.cloudAssist`, to decide whether to ask. `NetworkMonitor` (NWPathMonitor) retries D6 on reconnect.
- Recording: `LiveAudioRecorder` ends a take on interruption/route loss and keeps it for `stop()`; the level
  stream finishing while listening makes `VoiceCapture` call `onSilence` (save as after a pause) and set
  `endNotice = .interrupted`. The session is `.playAndRecord` with `.defaultToSpeaker`, `.duckOthers` and
  `.allowBluetoothA2DP`: Bluetooth headphones stay the output route, the microphone stays the phone's (HFP
  would switch the headset to call mode mid-start and record at call quality).
- Voice rules (CompassCore `VoiceRules.swift`, tested on Linux), wired by `VoiceCapture` and the docks:
  - Before recording, `VoiceRules.startProblem`: microphone off (I1), storage full (I4), then speech
    recognition off (`.speechOff`) or no on-device model for the user's language (`.noSpeechModel`).
    The speech problems stop every take whose words are the answer (goal, intention, step, why,
    reflection), so the dock offers "Type instead" in the I1 pattern before anything is recorded. A Today
    note (`keepsAudioWithoutWords`) still records and is kept as audio without words; its notes row says so.
    Audio is never deleted because transcription was unavailable.
  - Docks read `ritualMicProblem` = `VoiceRules.dockProblem`: the conditions (`conditions.microphone`,
    `speech`, `speechOnDevice`, `storageFull`, refreshed on each foreground and by `noteVoiceProblem` after a
    failed start) before the session's last failure, so a permission turned back on unlocks the dock.
    `.unavailable` (a call holds the microphone) keeps the mic: "Try again" on 712, typing as the link, no
    Settings link (`VoiceProblem.opensSettings`).
  - Recognition language: `VoiceRules.recognitionLocale` picks the recogniser for the first of
    `Locale.preferredLanguages`; none means `canTranscribeOnDevice == false` (no English fallback).
  - Ended for the user: `TakeEnd` (`.interrupted`, `.backgrounded`, `.timeLimit` from
    `SilenceDetector.stopReason`) sets `voice.endNotice`; the screen saves through `onSilence` as usual and the
    notice shows in Today's notes row or above the dock elsewhere (`VoiceSessionModifier`), until × or the
    next take.
  - Screen awake: `VoiceSessionModifier` (on `RootView`) sets `isIdleTimerDisabled` from
    `VoiceRules.keepsScreenAwake` (a take starting/listening/stopping, or B1 breathing with its voice dock,
    and only while active), so every way a take ends restores it. Entering the background ends a running take
    (`voice.systemEnded(.backgrounded)`) under a short background task, since the app has no background audio.
  - The start cue is a light haptic played before the microphone opens; there is no VoiceOver "Listening"
    (it would be picked up by the live microphone).
  - `VoicePlayback` stops on `AVAudioSession.interruptionNotification` (a call), so it never stays "playing".
  - Fakes simulate each failure: `FakeAudioRecorder(permission:storageFull:microphoneInUse:)` and
    `endTakeBySystem()`, `FakeSpeechTranscriber(permission:fails:hasOnDeviceModel:)`; flows in
    `CompassTests/VoiceFlowTests.swift`; screenshot extras `-variant speech-off | speech-unsupported |
    mic-unavailable | take-ended | time-limit`.

- Reminders: weekly repeating calendar triggers (`NotificationPlanner.schedule`) plus a background app refresh
  (`ReminderRefresh`, task id in project.yml). Trigger components come from CompassCore `ReminderTrigger`:
  floating (no time zone, the device's calendar) while the rhythm follows the phone, so after a flight 07:00
  fires at 07:00 local before Compass is opened; the pinned zone when I3 "Keep … time" pinned it. Silent
  (spec: one sound in the app). Not re-planned while a newer store blocks saving.
- Time zones (I3): the notice names the zone, not the identifier's city (`TimeZoneNoticeCopy`,
  `TimeZoneRules.zoneName`: "Eastern Time", never "New York" for a phone in Boston).
- Times on screen follow the 12/24-hour setting: `TimeOfDay.text(locale:)` with `\.timeLocale`, which
  `RootView` sets from `model.calendar.locale` (autoupdating live, en_GB in fixtures, so screenshots keep
  "07:00"); History uses the `jmm` template.
- Export: one zip in `tmp/CompassExport`, removed after the share sheet (`DataExport`). One export at a
  time for H1 and H2 (`ExportSession.shared`, CompassCore `ExportState`): the row is disabled and reads
  "Preparing…" meanwhile, a failure is said under it, and an empty result never opens a share sheet.
- Store from a newer Compass: `StoreProblemPresentation.of(problem)` (Core) is `.blockingUpdateScreen`, so
  `RootView` shows only `StoreUpdateRequiredView` ("Update Compass"; no onboarding, Today or sync); the file
  and its quarantined copy are kept. An unreadable file is `.alertOnce` (`StoreProblemAlert`).
- Cloud help endpoint: the Info.plist value; the `CompassCloudAssistEndpointOverride` user default is read
  in Debug only, and the Release job checks the key is absent from the binary.
- Morning step ideas never block navigation: Skip opens B3 at once ("Finding a step…"); the request is
  cancelled when the user records, types or leaves, and a late reply is dropped unless
  `MorningRules.acceptsIdeaReply` (still on the screen that asked, same request, not recording).
- Device names on new notes and the why: `SyncDevice.label` ("This iPad" on an iPad).
- A7's sync line says what `LiveSync.iCloudInUse` reports (`SyncCopy`).
- `Compass/Resources/PrivacyInfo.xcprivacy` lists the required-reason APIs; update it with new API use. The
  widget extension has its own `CompassWidget/PrivacyInfo.xcprivacy` (file timestamps only, through
  CompassCore's store stamp); CI checks both are in their bundles.

## Rules for flow agents

- Edit only your `Features/<Flow>/` folder. Keep `static func view(for: ScreenID) -> some View` in the
  entry file; add as many files as you like next to it. Need a new shared action? Add
  `extension AppModel { … }` in your folder. Need a new component or token? Ask, or add it in your
  folder first; do not fork the design system.
- Shared files (ScreenID, ScreenRegistry, AppModel, LaunchOptions, DesignSystem) already know all 66
  screens. If you truly must change one, keep it additive.
- **The only local check for SwiftUI files is `swiftc -parse <file>`** (Linux has no SwiftUI). It catches
  syntax only. Real type-checking happens in CI; push and read the logs.
  `export PATH=/opt/swift/usr/bin:$PATH` first. CompassCore changes: `cd Packages/CompassCore && swift test`.
- No streaks or scores anywhere. One sound: the completion click. Every icon button gets an
  accessibility label. Respect `@Environment(\.motionReduced)` (Reduce Motion, forced on in screenshots).

## Adding / building a screen

1. Find the ID's board in `design/compass-v3/source/boards/<flow>.html` (exact copy) and its render
   `design/compass-v3/renders/screens/<ID.designRender>` (e.g. `ScreenID.c4.designRender == "V3Today-04.png"`).
2. In your entry file, switch on the ID:
   ```swift
   @MainActor @ViewBuilder
   static func view(for id: ScreenID) -> some View {
       switch id {
       case .d1, .d1L, .d7: EveningQuestionView(id: id)
       default: EmptyView() // ScreenRegistry sends only this flow's IDs
       }
   }
   ```
3. Build the view from `FlowScreen` (or `TodayScaffold`) + components, reading data from
   `@Environment(AppModel.self) private var model` (`model.today`, `model.goal`, `model.part(id)`,
   `model.conditions`, `model.fixture?.transcript`, `model.fixture?.selectedDay`).
4. Navigate with `model.go(.e2)` (push), `model.back()`, `model.replace(with: .b2)` (turn-taking in place),
   `model.reset(to:)`, `model.closeRitual()` (Close on morning/evening), `model.goToEntry()`.
5. Transient states (keyboard up, sheet open, recording, transcript expanded) are drawn by your view for
   that ID: e.g. C6 renders the card with `.compassSheet(isPresented: .constant(true), height: 312)`.
   The simulator has no software keyboard in CI, so draw keyboard states with the field focused-looking
   (`UnderlineField(showsFocus: true)`) and a placeholder keyboard block (#1C1C1F, 508–844) if needed.

## ScreenID, fixtures, launch arguments

- `ScreenID` (CompassCore) has a case per board state; raw value = board ID (`"C11b"`, `"D1L"`).
  `id.flow`, `id.title`, `id.caption`, `id.label` ("C4 · Just completed"), `id.isLargestText`,
  `id.designRender`, `Flow.today.screens`.
- `Fixtures.fixture(for: id)` → `ScreenFixture { now, calendar, snapshot, conditions, transcript, selectedDay }`.
  Reference day: Tuesday 10 Nov 2026, Europe/London (I3 uses Asia/Tokyo). Goal since 14 Apr; the last
  9 weeks of history match history.html. Copy constants: `Fixtures.goalText`, `.intentionText`,
  `.stepTitle`, `.noteText`, `.reflectionSummary`, `.longStepTitle`, `.pitchStepTitle`, …
- Launch args: `-screen <ID>` loads the fixture into `AppModel` (in-memory store, fake services, fixed
  clock) and shows that screen; `-ax5` forces Dynamic Type AX5 (automatic for A8, B8, C11, C11b, D7, D8,
  E6); `-uitest` forces reduced motion; `-variant restore-choice|reminders-off|update-required|icloud-off|
  exporting|export-failed` (with `-screen A1`/`H1`/`A1`/`A7`/`H1`/`H1`), `long-reflection` (D5, E2, G2),
  `nothing-said` (D3), `typing` (D3 typing a reflection, keyboard drawn) or `look-back` (C3) draws a state no board shows, for the screenshot extras. The
  typing variants (`edit-note`, `add-words`, `delete-note` on C3; `add-part`, `edit-part`, `remove-part` on
  G1; `long-text` on B3/B5/B8/C10; `change-step` on C10; `note-under-notice` on I2) draw keyboard and
  long-text states; the keyboard ones draw a keyboard where the system's would be and tell `KeyboardFrame`
  it is up (`SimulatedKeyboard`). Without `-screen`, the app loads the JSON store
  and opens on `ScreenID.entry(for: model.phase, today:)`.
- The harness is **Debug only**: `LaunchOptions.parse()` returns the defaults in Release, and
  `LaunchHarness` (fixture and fake wiring), `MovableClock` and `TapThroughClockControl`
  (`App/DebugHarness.swift`) are compiled out. The `release` CI job builds Release (simulator, unsigned,
  stripped) and fails if `scripts/check_harness_strings.sh` finds their markers; the `app` job checks the
  same markers are in the Debug build, so the check can't pass vacuously.
- `DayEngine` rules: no goal and no history → onboarding; an achieved/ended goal (or history without a
  goal) → `goalEnded`, Today's frame with "Set the next goal" (never A1); ≥30 quiet days → F3; 3–29 →
  F2; 1–2 → smaller suggested step (F1 frame); ≥ evening time (21:00) → D1 / D2 / D2b until reflected;
  before noon, morning not handled → B1 (B7 on day 3, B4-style naming in the first week); noon–21:00 →
  B6; else Today. The rhythm is clamped to A6's limits (morning 04:00–11:45, evening 17:00–23:45).
  `phase` and `morningPlan` share one planning function.
- The entry screen follows the clock (`AppModel+Clock.swift`): on becoming active, on clock/zone changes
  and at each boundary (noon, the evening time, midnight; `SystemServices` arms the timer), a morning,
  Today, evening or return root is replaced by the new entry screen when `DayEngine.clockMoved` says the
  day or its part moved on. It waits while something is said or typed; an evening answer saves to the
  day the evening opened on (`EveningSession.dayKey`). A saved evening (D5, D6, D6b) left open past
  midnight stays until the user closes it or leaves the app (`EveningEntry.holdsSavedEvening`); Close
  after midnight opens the new day's screen.
- Closing the evening question puts it off, not away (`EveningEntry`, `model.eveningClosedOn`): Today
  shows, with a "Look back" notice above the latest note, and anything that lands on the entry screen
  meanwhile (adding a step from Today, a merge) lands on Today. Going to the background ends the put-off,
  so the question shows again on return; a tapped reminder or the notice opens it at once.
- Session state is owned by `AppModel`, one per model (so tests never share it): `model.voice`
  (`VoiceCapture`), `model.morningSession`, `model.eveningSession`, `model.onboardingDraft`,
  `model.restoreRouting`, `model.historySelection`, `model.todaySession` (Today's typed note and "Change
  step" drafts, kept apart and kept across a rebuilt Today), `model.system` (`SystemServices`). Only stateless or
  process-wide services stay `static let shared` (`VoiceStorage`, `VoicePlayback`, `AudioTombstoneLog`,
  `KeyboardFrame`), each with a comment saying why.
- A sync merge that changes today's phase (`DayEngine.sameStage`) and a tapped reminder judge the screen
  like the clock (`refreshEntryAfterMerge`, `openFromReminder`); mid-answer they wait (`pendingEntryMove`).
  Mid-answer includes typed text outside Today and the rituals: E4 and A2–A5 by screen
  (`EveningEntry.holdsTypedText`), G1's goal or part field and a History note sheet by
  `model.holdTypedText(_:for:)`.
- Evening reflections (`ReflectionRules`, `EveningFlow.swift`): a take stops on a 6 s pause
  (`SilenceDetector.reflectionPause`; short answers keep 2.5 s). With no summary the title is the words when
  they fit 60 characters, else their opening (`headline(from:)`), and the full words take the Transcript
  slot; D5 and E2 cap the title at 3 lines (5 at AX). G2 titles a step day moved by its reflection the same
  way (`achievedStepTitle(for:)`, same line cap) with no Transcript row; the words stay on the day in History. "Record again" keeps the saved reflection and its
  audio until the new take is saved with words; Close or an empty take keeps the old one
  (`ReflectionRules.settle`). Before anything is said, D3/D4 offer "Back" to the question (Done's
  completion of the step is undone).
- Notes: a voice note takes its recording's id (`<note id>.m4a`, `NoteRules`); Today's notes row, the
  notes list and E2 open `NoteDetailSheet` (the player opens paused; Edit note; Delete note asks first, as
  a level of the same sheet, since it removes the recording on every device). G1's "Remove part" asks the
  same way. "Delete step" acts at once, as on C6's board. Today's notes row shows a notice (microphone,
  failed save, time zone, reminders) with today's latest note under it, 16 apart, so a saved note is never
  hidden by a notice.

## Design system (SwiftUI port of kit.css)

Deliberate differences from the renders are listed in `docs/DESIGN_DEVIATIONS.md`.
Everything on screen comes from `Compass/DesignSystem`. Features compose these pieces; they don't set
fonts, draw their own docks, notices, chips or sheets, or use system menus, alerts or pickers.

**Tokens.** Colours `.ground .surface .raised .line .line2 .ink .noticeInk .ink2 .ink3 .dim .destructive .scrim`
(`ShapeStyle` statics). Text is never `.dim` (3.8:1): placeholders use `.ink3` (5.7:1).
`Space.xs/s/m/l/xl = 8/16/24/32/48`, `Radius.card 24 / tile 12 / pill(h)`, `ControlSize`, `IconSize`
(`xs 16 · s 20 · i 24 · m 28 · l 36`, kit.css `svg.*`), `Motion` (`turnTaking` 200 ms, `answerToRecord` 240 ms,
`complete` 240 ms, `breath` 4 s; every one cut with Reduce Motion / `-uitest`).

**Type.** `CompassType`: `display 44/48 · title 34/40 · live 24/32 · heading 22/28 · body 17/24 · caption 15/20 ·
micro 13/16 mono` plus the board-only tokens `label` (13/16 Inter 500, History day labels), `nav` (17 → 22 at
AX), `bodyMono` (Settings times), `time` (28/32 mono, A6), `numeral` (96, −0.05em, F2) and `clock` (96,
−0.04em, I5). Each scales along the spec's curve to its AX5 size (micro is `mono axC` 22/28 at AX).

**Text: one primitive.** `CompassText(_:style:weight:color:)` (or `runs:` for live words) sets every style on
the spec's exact line boxes: a UILabel with a fixed paragraph line height, glyphs centred in each box as CSS
does, and no line-break strategy, so lines break like the boards (SwiftUI's `Text` can't go below the font's
natural line, so title/display grew 1–2pt a line, and it pushes a word down to avoid orphans). It reads the
environment like `Text`: Dynamic Type, `.lineLimit`, `.multilineTextAlignment`, `.truncationMode(.head)`
(keeps the newest words), `.minimumScaleFactor`; colour is a parameter. Typed text uses
`CompassTextEditor` (UITextView, same line boxes, ink3 placeholder, `lines:` range, Return submits) through
`UnderlineField` and `BoxedField`. Only a lone Return submits; pasted or dictated text keeps its words with
line breaks turned into spaces (`TextEntryRules`). While the keyboard is up, `UnderlineField` shows only the
lines that fit between its top and the lifted action on the current screen (`TypingLayout.visibleLines`,
8pt least gap, `reserveBelow` for B5's chip) and scrolls inside beyond that, caret in view; a field capped
to one line still wraps. A field in a scrolling column passes its own cap (`maxVisibleLines`): D3/D4 typing on
a phone shorter than 844 scrolls the question and field as one column ending 8 above the lifted action, opened
on the field, with the question under a 40pt top fade (`TopFade`) when they don't fit. Today's note and "Change step" field (`TodayNoteField`) is one line as drawn and
grows upward from its 56pt slot to four lines, then scrolls. `.compassFont` remains only for the widget extension (no UIKit there; the
app's I6 board passes `CompassText` into `TodayWidgetContent`).

**Layout.** `FlowScreen { … }` + `.region(.nav | .subject | .focal | .focalTop | .middle(top:) | .wave | .dock |
.buttonDock | .buttonDockHigh | .linkDock | .labels | .player | .todayDock | .aboveKeyboard | .keyboard |
.custom(top:bottom:inset:) | .growsUp(bottom:))`. `.aboveKeyboard` is keyboard-relative (16 above the real
keyboard via `KeyboardFrame`, or the estimated one: 508 on 844, 260pt tall on iPhone SE); draw screenshot
keyboards with `KeyboardPlaceholder().region(.keyboard)`. `.scrollingRegion(_:)` places text that can
outgrow its region at large sizes: it sits on the region's lines, and scrolls inside it (starting at the top)
instead of running into the dock (A1, A2, A5–A7, R1–R3, F2, F3, G2, B1's goal). `SubjectLine` stops at the
spec's three lines (tail truncation). `TodayScaffold(onHistory:onSettings:
trailing:header:notes:card:dock:overlay:)`; `trailing` swaps Settings for a visible escape (C10 "Cancel"). On
screens shorter than 740pt (`TodayLayout`, iPhone SE) the card and dock sit 84pt lower (the home-indicator
margin a Home-button phone doesn't need) and the notes row scrolls with the header, so the goal is never
clipped at rest; 844 keeps the boards' frame. `.fadesBottomWhenClipped(trailingPadding:)` fades a scroll
view's cut last 48pt until scrolled (G1 on short phones).

**Sheets.** `CompassSheet(height:label:dismissTitle:contentTop:onDismiss:content:actions:)` /
`.compassSheet(isPresented:…) { content } actions: { … }`. `height` is the board's height at Large; the sheet
grows to fit its content up to the safe top and the content scrolls beyond that. Actions sit bottom-anchored
(last one on 684–740, the 712 line) and the escape link (`dismissTitle`, "Cancel"/"Close") is always drawn on
744–792: no hidden gestures (the scrim tap and VoiceOver escape also dismiss). While the keyboard is up (a
field in the sheet is focused; the sheet is modal) the sheet rides on it: it rises by the keyboard's height
less its 52pt bottom margin (`TypingLayout.sheetLift`, from `KeyboardFrame`), so Cancel sits on the keys
and Save, the field and the heading stay above them; its height cap drops by the same amount and the
content scrolls if it no longer fits (E4 on iPhone SE). Levels inside a sheet (C6 →
Counts toward, E4 → part / delete) swap its content; Cancel goes one level back. Built on it:
`.confirmSheet(isPresented:title:message:confirm:role:onConfirm:)` (replaces `confirmationDialog`),
`.partPickerSheet(isPresented:parts:selected:onPick:)` and `PartPickerRows` (replace `Menu`), and
`TimeStepperRow` (A6's − 07:00 + row, used by Settings instead of a wheel `DatePicker`).

| Component | kit.css | Notes |
|---|---|---|
| `MicButton(mode: .idle/.rings/.breathing/.listening/.recording, size:icon:label:action:)` | `.mic` `.ringw` `.glow` `.stop` | breath 4 s, still when reduced |
| `Waveform(levels:lit:count:isStatic:)`, `LevelBar(level:)`, `MiniWaveform(levels:)` | `.wavebar`, `.minw` | level bar when reduced unless `isStatic` (fixture bars) |
| `ChoiceCircles(yes:no:yesIcon:onYes:onNo:)` | `.dockc` `.choice` | check 36; the tapped circle becomes the mic in 240 ms; 72pt buttons at AX |
| `VoiceDock(micMode:micLabel:keyboardLabel:onKeyboard:onMic:side:)`, `DockSkip` | `.dock` `.side` | the one voice dock; keyboard glyph 28 at AX |
| `TodayDock(recording:typingFirst:levels:onKeyboard:onNote:)`, `NotePill` | `.tdock` `.pill` | `typingFirst` swaps the jobs (Start with: Typing) |
| `Player(duration:isPlaying:levels:showsRedo:onPlay:onRedo:)` | `.player` | 80 tall on 712; redo 20 (28 at AX); duration micro |
| `PrimaryButton`, `SecondaryButton` | `.btn` `.btn2` | icon 20 (28 at AX); `role: .destructive`; `.disabled` dims the primary to 0.4 (`ControlSize.disabledOpacity`) |
| `LinkButton(_:tone: .quiet/.ink/.destructive, style:padding:minHeight:)` | `.lnk` | never under 44 × 44 |
| `ButtonDock(primary:primaryIcon:role:link:onPrimary:onLink:)` | `.dockb` + `.dockl` | places itself |
| `CircleButton(_:label:style: .outline/.ink/.fill, size:iconSize:)` | `.c56` | |
| `IconButton(_:label:bare:tint:iconSize:)` | `.ic44` | |
| `NoteRow(note:count:action:)` / `NoteRow(text:spoken:meta:…)` | `.note` | the one note row; meta drops at AX |
| `Chip(title:icon:iconTint:trailing:accessibilityLabel:tint:action:)` | `.chip` | the one chip; no action = static (E2); grows at AX |
| `Notice(icon:text:actions:layout: .inline/.stacked, actionSpacing:actionHeight:centred:onDismiss:)` | `.notice` | the one notice (I1–I4, D6, D6b, Today); 44pt action targets |
| `Tile`, `ListRow(icon:tile:title:value:valueStyle:showsTopLine:lineColor:tint:action:accessory:)`, `RowChevron` | `.tile` `.lr` | |
| `CompassSwitch(label:isOn:)` | `.sw` | |
| `UnderlineField(prompt:text:style:lines:focused:showsFocus:label:onSubmit:)`, `BoxedField` | `.field` | on `CompassTextEditor` |
| `StepCard(…)`, `CompletionCircle` + `Feedback` | `.slot` `.c56.done` | min 176, grows up; 240 ms fill, one click |
| `NavBar(leading:trailing:progress:solid:scalesText:)`, `NavItem.close(_:)/.back/.quietBack/.text/.icon` (`iconSize`) | `.nav` `.navb` | `scalesText`: 24 → 28 icons, 17 → 22 text, 16 → 20 chevrons at AX |
| `ProgressDots`, `SubjectLine(icon:text:redoLabel:onRedo:)` | `.prog` `.ctx` | symbol 20 (28 at AX), redo 20 |
| `LiveTranscript(settled:pending:style:)` | `.live` + `.dim` | |
| `SegmentedPill`, `OptionCard` | history `.seg` `.opt` | 44pt segment targets |
| `DayMarkView(mark:size: .week/.line)`, `GoalEndMarker(achieved:size:)` | history `.dot` `.dr` `.tm` | the one history mark (E1 rows, E3 weeks, E2 subject) |
| `KeyboardPlaceholder` | `.keys` | screenshots only |
| `Icon(_:size:)`, `CompassIcon` (34 cases) | `symbols.html` | |

## CI loop and screenshots

`.github/workflows/ios.yml` runs on every push, on pull requests and on manual dispatch (optional `screens`
input like `C3,C4`). The workflow is read-only; only the `screenshots` job has `contents: write`, and it runs
only for a push to a branch (not a tag) other than the default one, committing the PNGs back to that branch
(`github.ref_name`). Any concurrency warning fails the run (fix it or `@preconcurrency import`; every
`@unchecked Sendable` carries a one-line justification). `TapThroughTests` (launch arg `-tapthrough`: the live
flow from A1 on fakes, an in-memory store and a movable clock) drives A1 → A7 → B1 → B4/B5 → C3 + a typed
note → 21:05 → D1 → D5 and fails on any broken hop:
1. `core` (ubuntu, swift:6.2): `swift test` in `Packages/CompassCore`.
2. `app` (macos-26, Xcode 26.6): `xcodegen generate`, build app + widget + UI tests on the iPhone 16e
   simulator (iOS 26.2, 390×844 pt; falls back to 17e), run `CompassTests` (unit), run `ScreenshotTests`, scale each PNG to
   390×844 with `sips`, commit `renders/ios/<ID>.png` (+ `README.txt` with run URL) back to the branch
   with `[skip ci]`. `ScreenshotTests.testZ_Extras` adds `renders/ios/extra/` (A1's restore question,
   H1's Reminders row, Update Compass, A7 without iCloud, H1 exporting / export failed, at Large and AX5)
   and checks their controls are on screen. The tap-through test runs in the same job, and the privacy
   step checks the app's and the widget's manifests.
   `testZ_TypingExtras` shoots the typing variants (`CompassUITests/TypingExtras.swift`) to
   `renders/ios/extra/<ID>-<variant>[-ax5].png` and checks the field, Save and Cancel sit above the keys.
3. `small` (macos-26, in parallel with `app`): an iPhone SE simulator (375×667 pt) runs the keyboard pass
   (`renders/ios-se/A4k|B5|C10.png`, plus the size-dependent typing variants as
   `renders/ios-se/<ID>-<variant>.png`, `testTypingStatesFitOnSmallScreens`) and all 66 screens
   (`renders/ios-se/all/`, no extras), published by the `screenshots` job with the rest.
4. `release` (macos-26): Release build without the test harness (above).

Last green run: https://github.com/0xSMW/Compass/actions/runs/43740739724 (66/66 screenshots).
`renders/ios/README.txt` names the run and commit that produced the current PNGs.

Loop: push → watch the run (GitHub MCP `actions_list` / `get_job_logs` with `failed_only`) → `git pull`
→ open `renders/ios/<ID>.png` next to `design/compass-v3/renders/screens/<designRender>` and compare.
Build errors appear in the "Build app, widget and UI tests" step (grep for `error:`). Always
`git pull --rebase` before pushing: CI commits screenshots to the same branch.
