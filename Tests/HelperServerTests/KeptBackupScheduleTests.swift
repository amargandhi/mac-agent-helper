import Testing
import HelperCore
import HelperOperations

struct KeptBackupScheduleTests {
    @Test func countFailureAloneDoesNotStartAnotherSave() {
        var status = CopiesStatus(), second = BackupState()
        second.problems = [CopyProblem("counts", "Counts unavailable.")]
        status.backup = second
        #expect(!BackupSchedule.needsRetry(status))
        status.backup?.behind = 1
        #expect(BackupSchedule.needsRetry(status))
        status.backup?.waitingFor = HistoryWait("drive", "Waiting for the drive.")
        #expect(!BackupSchedule.needsRetry(status))
        #expect(BackupSchedule.check(status, lastLook: nil).away)
        status.backup?.waitingFor = nil
        status.backup?.behind = 0
        status.backup?.problems.append(CopyProblem("copy", "Copy stopped."))
        #expect(BackupSchedule.needsRetry(status))
        status.backup = second
        status.failed = true
        #expect(BackupSchedule.needsRetry(status))
    }
}
