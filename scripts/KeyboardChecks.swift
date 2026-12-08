import Foundation

@main struct KeyboardChecks {
    @MainActor static func main() throws {
        var registration = KeyboardRegistrationRecovery()
        precondition(!registration.needsRepairAfterFailure(enabled: false))
        precondition(!registration.needsRepairAfterFailure(enabled: true))
        registration.endRequest()
        precondition(!registration.needsRepairAfterFailure(enabled: true))
        registration.receivedReply()
        precondition(!registration.needsRepairAfterFailure(enabled: true))
        precondition(registration.needsRepairAfterFailure(enabled: true))
        precondition(!registration.needsRepairAfterFailure(enabled: true))
        registration.receivedReply()
        precondition(!registration.needsRepairAfterFailure(enabled: true))
        precondition(registration.needsRepairAfterFailure(enabled: true))
        // Block the UI thread while a simulated cold helper takes longer than the
        // old three-second deadline. Renewals and replies must continue independently.
        let heartbeat = KeyboardLeaseHeartbeat()
        let coldReply = DispatchSemaphore(value: 0)
        let renewed = DispatchSemaphore(value: 0)
        var requests = 0
        heartbeat.start(interval: .milliseconds(100), send: { reply in
            requests += 1
            if requests == 1 {
                DispatchQueue.global().asyncAfter(deadline: .now() + 3.3) { reply(true, "ready") }
            } else {
                reply(true, "renewed")
            }
        }, update: { _, message in
            if message == "ready" { coldReply.signal() } else { renewed.signal() }
        }, timeout: { preconditionFailure("cold start disconnected a functioning helper") })
        precondition(coldReply.wait(timeout: .now() + 7) == .success)
        precondition(renewed.wait(timeout: .now() + 1) == .success)
        heartbeat.cancel()

        if CommandLine.arguments.contains("--long-stall") {
            let lease = KeyboardLeaseHeartbeat()
            let confirmations = DispatchSemaphore(value: 0)
            lease.start(send: { $0(true, "confirmed") }, update: { _, _ in confirmations.signal() },
                        timeout: { preconditionFailure("healthy connection timed out during UI stall") })
            // The 13th reply arrives after 48 seconds, across three 15-second lease
            // periods. No main run-loop mode or inventory callback can run here.
            for _ in 0..<13 { precondition(confirmations.wait(timeout: .now() + 8) == .success) }
            lease.cancel()
            print("PASS: renewals across a 48-second main-thread stall")
        }
        let suite = "tactora.keyboard.tests.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let builtin = KeyboardDevice(id: "internal", name: "Built-in", transport: "SPI", builtIn: true, connectionID: 1)
        let external = KeyboardDevice(id: "bt-a", name: "Bluetooth A", transport: "Bluetooth", builtIn: false, connectionID: 2)
        let other = KeyboardDevice(id: "bt-b", name: "Bluetooth B", transport: "Bluetooth", builtIn: false, connectionID: 3)
        let map = KeyboardMapping(source: 0x7000000e3, destination: 0x7000000e2)
        let original = KeyboardMapping(source: 0x700000039, destination: 0x700000029)
        let backend = FakeKeyboardBackend(); backend.inventory = [builtin, external, other]; backend.maps[external.id] = [original]
        let controller = KeyboardController(backend: backend, defaults: defaults)
        controller.setEnabled(true)
        try controller.save(KeyboardProfile(device: external, mappings: [map], disableBuiltIn: true))
        precondition(backend.maps[external.id] == [original, map] && backend.maps[builtin.id] == nil && backend.maps[other.id] == nil)
        precondition(controller.blocked == [builtin] && backend.blocks == [builtin.id])
        // The daemon can release its handle while the selected external remains connected.
        backend.blocks.removeAll()
        backend.failBlock = true
        controller.refresh(retry: true)
        precondition(controller.blocked.isEmpty && controller.errors[builtin.id] == "occupied")
        backend.failBlock = false
        controller.refresh(retry: true)
        precondition(controller.blocked == [builtin] && backend.blocks == [builtin.id])
        let writeCount = backend.writes
        for _ in 0..<20 { controller.refresh() }
        precondition(backend.writes == writeCount, "idle polls must not rewrite system maps")
        backend.inventory = [builtin, other]; controller.refresh()
        precondition(backend.blocks.isEmpty, "disconnect must release built-in")
        backend.inventory = [builtin, external, other]; controller.refresh()
        precondition(backend.blocks == [builtin.id])
        controller.setPaused(true); precondition(backend.blocks.isEmpty && backend.maps[external.id] == [original])
        controller.setPaused(false); precondition(backend.blocks == [builtin.id])
        backend.failDiscovery = true; controller.refresh(); precondition(backend.blocks.isEmpty && backend.protectionTriggers.isEmpty)
        backend.failDiscovery = false; backend.failBlock = true; controller.refresh()
        precondition(controller.blocked.isEmpty && controller.errors[builtin.id] == "occupied")
        backend.failBlock = false
        controller.stop(); precondition(backend.maps[external.id] == [original])
        let reopened = KeyboardController(backend: backend, defaults: defaults)
        precondition(reopened.profile(for: external).disableBuiltIn && reopened.profile(for: external).mappings == [map])
        reopened.setEnabled(true)
        backend.maps[external.id] = [original] // an external tool took ownership
        reopened.refresh(); precondition(reopened.errors[external.id] != nil)
        reopened.stop(); precondition(backend.maps[external.id] == [original], "stop must not overwrite another tool")
        do { try reopened.save(KeyboardProfile(device: external, mappings: [map,map])); fatalError("duplicate accepted") } catch {}
        precondition(reopened.profile(for: external).mappings == [map])
        try reopened.save(KeyboardProfile(device: builtin, disableBuiltIn: true))
        precondition(!reopened.profile(for: builtin).disableBuiltIn)
        // Two selected externals: disconnecting either alone must not release protection.
        try reopened.save(KeyboardProfile(device: other, disableBuiltIn: true))
        reopened.setEnabled(true); backend.inventory = [builtin, other]; reopened.refresh()
        precondition(backend.blocks == [builtin.id])
        backend.inventory = [builtin]; reopened.refresh(); precondition(backend.blocks.isEmpty)
        reopened.stop()
        backend.inventory = [builtin, external]
        reopened.setEnabled(true)
        let afterCrash = KeyboardController(backend: backend, defaults: defaults)
        afterCrash.setEnabled(false)
        precondition(backend.maps[external.id] == [original], "journal restores owned maps after a crash")
        reopened.stop()
        print("PASS: background heartbeat during blocked UI and cold startup, helper release and recovery, per-device mapping, persistence, external disconnect, multiple triggers, sleep, fail-open, conflicts and rollback")
    }
}
