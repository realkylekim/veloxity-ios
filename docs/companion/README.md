# Companion delivery and recovery

The [source review](../CompanionSources.md) records the pinned upstream revisions and native package. The app and Console each bundle CompanionSkills.json. Compare the SHA-256 of the app resource against the JAR entry BOOT-INF/classes/CompanionSkills.json before release.

| Previous Dot thread | Restored thread | Companion settings | Saved memory |
| --- | --- | --- | --- |
| ![Old error rows](before.png) | ![Dot after reopening](after.png) | ![Skills](skills.png) | ![Private notes](memory.png) |

## Delivery contract

An ordinary Dot text message and its delivery record share an atomic archive write. The message UUID stays stable. A claim persists the attempt and retry deadline before inference. The in-flight assistant cell is ephemeral. A successful result and removal of pending delivery records share a write. An explicit stop sets the cancellation marker. Legacy interrupted turns lack cancellation provenance, so reopening cannot resubmit them.

The foreground worker checks for pending work on open, app activation, model transfer events, connectivity restoration, and the retry deadline. Automatic attempts start 15 seconds apart and double up to a 30-minute interval, with a limit of ten attempts. A new message can fold outstanding compatible turns into a single request. Account, selected endpoint, and Dot routing are separate boundaries. The local worker cannot run while iOS has suspended the app. Timers never advance receipts.

For the optional private Console route, apply V63 and V64 before enabling routing in the cloud Dot's companion settings. The iOS client posts plain text with a conversation UUID and a request UUID to POST /api/v1/dots/runs. It polls by run UUID and consumes activity by sequence through GET /api/v1/dots/{id}/activity. Files, plugin actions and ordinary streaming chat do not use this endpoint. The server rejects conflicting request reuse and fences delayed completions with worker leases. Server-side cancellation requires connectivity. A local stop prevents local replay but does not prove remote cancellation if the request has already left the device.

A local read timestamp is captured after context preparation. A server read records the worker loading the request context. Neither means a human saw the message. Sharing a read receipt for a completed run requires an explicit action. Backups transfer history, not execution rights. Private companion notes are not part of the iCloud archive.

## Verification

Run WorkspaceTests.testCompanionPackageAndMemory, testDotCheckpointBatch, testDotSilentRecoveryWithInstalledWeights, testICloudSettings and testICloudArchive. The recovery test verifies the pinned SmolLM2 Q4_K_M file before exercising unavailable inference, archive reload, one merged generation and cancellation. InlineConversationTests.testCompanionSettings covers the main confirmation button and reopening the saved draft.

Before shipping, verify a signed build on hardware, real Console failover, two-device reconciliation, cancellation across a disconnect, and per-participant activity with the deployed migrations. Do not infer support for generated video, consistent identity across media or autonomous calling from a successful text generation test.
