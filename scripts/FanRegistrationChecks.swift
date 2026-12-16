import AppKit
import ServiceManagement
@main struct FanRegistrationChecks {
 @MainActor static func main() async throws {
  let requestSent = DispatchSemaphore(value: 0)
  var droppedReply: FanHeartbeat? = FanHeartbeat(send: { _ in requestSent.signal() }, timedOut: {})
  withExtendedLifetime(droppedReply) {
   precondition(requestSent.wait(timeout: .now() + 4) == .success)
  }
  droppedReply = nil // Simulate disconnect while the helper has dropped its reply.
  let didTimeOut = DispatchSemaphore(value: 0)
  var unanswered: FanHeartbeat? = FanHeartbeat(send: { _ in }, timedOut: { didTimeOut.signal() })
  withExtendedLifetime(unanswered) {
   precondition(didTimeOut.wait(timeout: .now() + FanEngine.leaseDuration + 1) == .success,
                "Missing reply must trigger connection recovery")
  }
  unanswered = nil
  let repeats = DispatchSemaphore(value: 0)
  let heartbeat = FanHeartbeat(send: { done in repeats.signal(); done() }, timedOut: { preconditionFailure() })
  withExtendedLifetime(heartbeat) {
   for _ in 0..<3 { precondition(repeats.wait(timeout: .now() + 4) == .success, "Heartbeat must run while the main actor is occupied") }
  }
  // An old helper resets its 60s idle clock on every rejected connection.
  var rejected = FanConnectionRecovery()
  let origin = Date(timeIntervalSince1970: 100)
  for n in 0..<3 {
   let sent = origin.addingTimeInterval(Double(n * 10))
   rejected.scheduleRetry(after: sent)
   let waiting = rejected.failedHandshake(at: sent.addingTimeInterval(1))
   precondition(waiting == (n == 2))
  }
  let lastFailure = origin.addingTimeInterval(21)
  precondition(!rejected.canAttempt(at: lastFailure.addingTimeInterval(60)), "Leave the old daemon a full idle interval")
  precondition(rejected.canAttempt(at: lastFailure.addingTimeInterval(66)))
  rejected.reset()
  precondition(rejected.canAttempt(at: lastFailure))
  var recovery = FanConnectionRecovery()
  let start = Date(timeIntervalSince1970: 1_000)
  precondition(recovery.canAttempt(at: start))
  for delay: TimeInterval in [2, 4, 8, 10, 10, 10, 10, 10] {
   recovery.scheduleRetry(after: start)
   precondition(!recovery.canAttempt(at: start.addingTimeInterval(delay - 0.1)))
   precondition(recovery.canAttempt(at: start.addingTimeInterval(delay)), "Failures must never exhaust recovery")
  }
  recovery.reset()
  recovery.scheduleRetry(after: start)
  precondition(recovery.canAttempt(at: start.addingTimeInterval(2)), "Success/manual retry resets backoff")
  precondition(FanConnectionRecovery.configurationTimeout >= 30, "Cold launch can take 26 seconds")
  let suite = "tactora-fan-recovery-checks"
  let defaults = UserDefaults(suiteName: suite)!
  defaults.removePersistentDomain(forName: suite)
  defer { defaults.removePersistentDomain(forName: suite) }
  var now = start, probes = 0
  let manager = FanControlManager(defaults: defaults, now: { now }, competing: { false }, readSnapshot: { throw FanControlError(message: "fixture") }, serviceEnabled: { probes += 1; return false })
  manager.setEnabled(true)
  precondition(probes == 1 && manager.enabled && !manager.active)
  for delay: TimeInterval in [2, 4, 8, 10, 10, 10, 10, 10] {
   let previous = probes
   now = now.addingTimeInterval(delay - 0.1); manager.poll()
   precondition(probes == previous, "No busy retry loop")
   now = now.addingTimeInterval(0.1); manager.poll()
   precondition(probes == previous + 1, "Manager must retry beyond three failures")
  }
  manager.setEnabled(false)
  let stopped = probes
  now = now.addingTimeInterval(600); manager.poll()
  precondition(probes == stopped && !manager.enabled, "Explicit off cancels automatic recovery")
  manager.start()
  manager.setEnabled(true)
  let center = NSWorkspace.shared.notificationCenter
  center.post(name: NSWorkspace.willSleepNotification, object: nil)
  let sleepingProbes = probes
  now = now.addingTimeInterval(900); manager.poll()
  precondition(probes == sleepingProbes && manager.enabled, "Sleep must suppress reconnection and retain intent")
  center.post(name: NSWorkspace.didWakeNotification, object: nil)
  precondition(probes == sleepingProbes + 1, "Wake should reconnect immediately")
  manager.stop()
  let otherController = FanControlManager(defaults: defaults, competing: { true }, serviceEnabled: {
   preconditionFailure("Never register or contact hardware while another controller is active")
  })
  otherController.setEnabled(false)
  otherController.toggleFullSpeed()
  precondition(!otherController.fullSpeed && !otherController.enabled && !otherController.active)
  precondition(FanLaunchDiagnostic.needsRegistrationRepair("last exit code = 78: EX_CONFIG\n job state = spawn failed"))
  precondition(!FanLaunchDiagnostic.needsRegistrationRepair("last exit code = 78: EX_CONFIG\n job state = running"))
  precondition(!FanLaunchDiagnostic.needsRegistrationRepair("last exit code = 0\n job state = spawn failed"))
  precondition(FanLaunchDiagnostic.needsRegistrationRepair("job state = running\n spawn type = background (5)"))
  precondition(!FanLaunchDiagnostic.needsRegistrationRepair("job state = running\n spawn type = interactive (4)"))
  precondition(!FanLaunchDiagnostic.needsRegistrationRepair("parent bundle version = 190\njob state = running"))
  precondition(!FanLaunchDiagnostic.needsRegistrationRepair("parent bundle version = 191\njob state = running"))
  var registrations = 0
  for status: SMAppService.Status in [.enabled, .requiresApproval] {
   try registerFanHelperIfNeeded(status: status) { registrations += 1 }
  }
  precondition(registrations == 0, "Keep existing registrations and pending approval across app builds")
  try registerFanHelperIfNeeded(status: .notRegistered) { registrations += 1 }
  precondition(registrations == 1)
  print("Fan heartbeat, reconnect and registration checks passed")
 }
}
