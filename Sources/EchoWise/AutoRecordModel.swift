import Foundation
import EchoWiseCore
import UserNotifications

/// 自动模式: on every check (default 15 s) look at the calendar, the screen and Teams.
/// - Start: a meeting you accepted is on, the screen is unlocked, Teams has the microphone open AND (when window
///   titles are readable) a Teams window carries this meeting's title -- for AutoRecordRules.joinChecks checks in a row.
///   Joining without audio does not start anything.
/// - Audio turned off mid-meeting: pause; resume as soon as Teams opens the microphone again.
/// - Stop: recorded the maximum length, or you left the meeting (meeting window gone), or audio is still off when
///   the scheduled meeting time is over. Leaving before the end keeps the meeting pending: rejoining records another
///   part into the same meeting, and the follow-up steps run once the meeting is over.
/// What runs afterwards is AutoRecordConfig.followUp (default: nothing, 只录音).
extension AppModel {
    func restartAutoLoop() {
        autoLoop?.cancel(); autoLoop = nil
        guard autoMode, onboardingDone else { return }
        autoLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.autoTick()
                let cfg = self?.autoConfig ?? AutoRecordConfig()
                let secs = (self?.autoFast ?? false) ? cfg.joinInterval : cfg.interval
                try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            }
        }
    }

    /// Turning the mode on asks for calendar access first; without it the mode stays off.
    func setAutoMode(_ on: Bool) async {
        if on, !CalendarReader.authorized {
            guard await calendar.requestAccess() else {
                errorMessage = String(localized: "EchoWise 没有读取日历的权限，自动模式无法开启。\n请到 系统设置 → 隐私与安全性 → 日历，允许 EchoWise 访问（完全访问），再回来打开。")
                autoMode = false
                return
            }
        }
        autoMode = on
        if on { await autoTick() }
    }

    func setAutoNotify(_ on: Bool) async {
        if on { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        autoNotify = on
    }

    private func markHandled(_ ids: [String]) {
        let new = ids.filter { !autoHandled.contains($0) }
        guard !new.isEmpty else { return }
        autoHandled = Array((autoHandled + new).suffix(300))
        UserDefaults.standard.set(autoHandled, forKey: "autoHandled")
    }

    /// Pause / resume the live recording on behalf of 自动模式 (a pause you made yourself is never undone).
    private static var mutedNote: String { String(localized: "提示：Teams 已关闭音频，录音自动暂停；重新开启音频后会自动继续。") }
    private func setRecordingPaused(_ on: Bool) {
        guard let id = recordingID, var m = meetings.first(where: { $0.id == id }) else { return }
        if on, m.status == .recording {
            recorder.pause(); systemCapture.paused = true; m.status = .paused
            m.error = Self.mutedNote
        } else if !on, m.status == .paused {
            recorder.resume(); systemCapture.paused = false; m.status = .recording
            if m.error == Self.mutedNote || m.error?.hasPrefix("提示：Teams 已关闭音频") == true { m.error = nil }
        } else { return }
        update(m)
    }

    func autoTick() async {
        let now = Date()
        let cfg = autoConfig
        let teams = (try? await offMain { AudioProcesses.teamsUsingMicrophone() }) ?? false
        let windows = AudioProcesses.teamsWindowTitles()   // nil = cannot read window titles
        let locked = AudioProcesses.screenLocked()
        let cal = calendar
        // The calendar changes slowly: read it at most every 30 s, so the fast join checks stay cheap.
        let events: [CalendarMeeting], days: HolidayDays
        if let c = calendarCache, now.timeIntervalSince(c.at) < 30, c.at <= now {
            events = c.events; days = c.days
        } else {
            let known = Set(UserDefaults.standard.stringArray(forKey: "calendarSelf") ?? [])
            events = (try? await offMain { cal.meetings(from: now.addingTimeInterval(-12 * 3600), to: now.addingTimeInterval(12 * 3600), knownSelf: known) }) ?? []
            if !cal.learnedSelf.isEmpty, cal.learnedSelf != known { UserDefaults.standard.set(Array(cal.learnedSelf), forKey: "calendarSelf") }
            days = (try? await offMain { cal.holidays(from: now.addingTimeInterval(-40 * 86400), to: now.addingTimeInterval(16 * 86400)) }) ?? .init()
            calendarCache = (now, events, days)
            let k2 = Set(UserDefaults.standard.stringArray(forKey: "calendarSelf") ?? [])
            autoUpcoming = (try? await offMain { cal.meetings(from: now, to: now.addingTimeInterval(14 * 86400), knownSelf: k2) }) ?? []
        }
        // every timed meeting today, each with the reason it will not be recorded (none = it would be)
        let today = events.filter { Calendar.current.isDate($0.start, inSameDayAs: now) && !$0.allDay }
        var blocked: [String: String] = [:]
        for m in today {
            blocked[m.id] = AutoRecordRules.reason(m, cfg, days: days)
                ?? (rejoinWatch[m.id] != nil ? String(localized: "已停止录音，退出并重新入会后会再次录制")
                    : autoHandled.contains(m.id) && autoSession?.event.id != m.id ? String(localized: "已处理过") : nil)
        }
        autoNext = autoUpcoming.filter { m in
            m.start > now && !m.allDay && !autoHandled.contains(m.id) && AutoRecordRules.reason(m, cfg, days: days) == nil
        }.min { $0.start < $1.start }
        let key = AutoRecordRules.dayKey(now)
        let dayNote: String? = days.rest.contains(key) ? String(localized: "今天是法定节假日") : days.work.contains(key) ? String(localized: "今天是调休上班日")
            : Calendar.current.isDateInWeekend(now) ? String(localized: "今天是周末") : nil

        // Joined = in THIS meeting with audio, held for AutoRecordRules.joinChecks checks in a row.
        let live = events.filter { AutoRecordRules.eligible($0, at: now, cfg) }
        let joinedNow = locked ? [] : live.filter { AutoRecordRules.joined($0, micOn: teams, windowTitles: windows) }
        var streak: [String: Int] = [:]
        for m in joinedNow { streak[m.id] = (joinStreak[m.id] ?? 0) + 1 }
        joinStreak = streak
        func joined(_ m: CalendarMeeting) -> Bool { (streak[m.id] ?? 0) >= cfg.joinChecksNeeded }
        // Stopped while still in the meeting: wait until you leave it, then let a rejoin record it again.
        for (id, left) in rejoinWatch {
            guard let ev = events.first(where: { $0.id == id }), now < ev.end else { rejoinWatch[id] = nil; continue }
            if !left, !joinedNow.contains(where: { $0.id == id }) { rejoinWatch[id] = true }
            if rejoinWatch[id] == true, joinedNow.contains(where: { $0.id == id }) {
                rejoinWatch[id] = nil
                autoHandled.removeAll { $0 == id }
                UserDefaults.standard.set(autoHandled, forKey: "autoHandled")
            }
        }
        autoFast = autoMode && autoSession == nil && !locked && !live.isEmpty
        autoStatus = AutoStatus(checked: now, teamsMic: teams, locked: locked, today: today, blocked: blocked, dayNote: dayNote,
                                joinedTitle: joinedNow.max { $0.start < $1.start }?.title)
        let candidate = AutoRecordRules.candidate(at: now, meetings: events.filter(joined), handled: Set(autoHandled), cfg, days: days)

        // An automatic recording is running.
        if var s = autoSession {
            guard recordingID == s.meetingID else {   // stopped or discarded by hand
                autoSession = nil
                if now < s.event.end { rejoinWatch[s.event.id] = false }   // rejoining later records it again
                return
            }
            // One meeting at a time: a later meeting takes over only once you have really joined it in Teams (its own
            // meeting window is open). Its start time alone, or an open microphone that may still be the running
            // meeting running late, never cuts the recording.
            if let next = candidate, next.start > s.event.start,
               AutoRecordRules.takesOver(next, from: s.event, micOn: teams, windowTitles: windows) {
                let id = s.meetingID
                stopRecording(runPipeline: true)
                rejoinWatch[s.event.id] = nil
                edit(id) { $0.error = String(localized: "提示：下一场会议「\(next.title)」已开始，自动录音已停止并切换到下一场。\(self.followNote(cfg))") }
                await startAuto(next, now: now)
                return
            }
            if teams { s.micOffSince = nil } else if s.micOffSince == nil { s.micOffSince = now }
            if let ts = windows {
                let open = ts.contains { AutoRecordRules.isMeetingWindowTitle($0, meeting: s.event.title) }
                if open { s.windowGoneSince = nil } else if s.windowGoneSince == nil { s.windowGoneSince = now }
            }
            let action = AutoRecordRules.decide(now: now, startedAt: s.startedAt, recorded: recordedSoFar,
                                                meetingEnd: s.event.end, micOn: teams, micOffSince: s.micOffSince,
                                                windowGoneSince: s.windowGoneSince, autoPaused: s.autoPaused, cfg)
            switch action {
            case .none: autoSession = s
            case .pause:
                let wasRecording = meetings.first { $0.id == s.meetingID }?.status == .recording
                setRecordingPaused(true)
                s.autoPaused = wasRecording
                autoSession = s
            case .resume:
                setRecordingPaused(false)
                s.autoPaused = false
                autoSession = s
            case .stop(.leftMeeting) where now < s.event.end:
                // Left before the meeting is over: stop now, and record another part if you rejoin.
                let id = s.meetingID
                stopRecording(runPipeline: false)
                rejoinWatch[s.event.id] = nil   // the pending part handles the rejoin (merged into this meeting)
                autoPending = AutoPending(meetingID: id, event: s.event, leftAt: now)
                edit(id) { $0.error = String(localized: "提示：检测到你已离开 Teams 会议，录音已停止。会议结束前重新入会会自动接着录，并合并到这场会议。") }
            case .stop(let r):
                let id = s.meetingID
                let why: String = switch r {
                case .maxDuration: String(localized: "已录满 \(Int(cfg.maxMinutes)) 分钟（退出并重新入会会再录一段）")
                case .leftMeeting: String(localized: "检测到你已离开 Teams 会议")
                case .meetingOver: String(localized: "会议时间已结束且 Teams 未开启音频")
                }
                stopRecording(runPipeline: true)
                if r != .maxDuration { rejoinWatch[s.event.id] = nil }
                edit(id) { $0.error = String(localized: "提示：\(why)，自动录音已停止。\(self.followNote(cfg))") }
            }
            return
        }

        // You left a meeting earlier: rejoining it records another part into the same meeting.
        if let p = autoPending {
            let ev = live.first { $0.id == p.event.id } ?? p.event
            if recordingID == nil, autoMode, now < ev.end, joined(ev), candidate.map({ $0.start <= ev.start }) ?? true {
                autoPending = nil
                await startPart(of: p.meetingID)
                if recordingID == p.meetingID {
                    autoSession = AutoSession(meetingID: p.meetingID, event: ev, startedAt: now)
                    if autoNotify { notifyAutoStart(ev.title, again: true) }
                }
                return
            }
            // The meeting is over, another meeting took over, auto mode is off, or you record by hand: finish it.
            if now >= ev.end || candidate != nil || !autoMode || recordingID != nil { finishPending() }
        }

        guard autoMode else { return }
        // You are already recording by hand: never start a second, duplicate recording for this meeting later.
        if recordingID != nil {
            let new = live.map(\.id).filter { !autoHandled.contains($0) }
            markHandled(new)
            for id in new where now < (live.first { $0.id == id }?.end ?? now) { rejoinWatch[id] = false }
            return
        }
        // Teams joined WITHOUT audio never opens the microphone, so nothing starts.
        guard let c = candidate else { return }
        await startAuto(c, now: now)
    }

    private func startAuto(_ c: CalendarMeeting, now: Date) async {
        markHandled([c.id])
        await startRecording(title: c.title.isEmpty ? String(localized: "Teams 会议") : c.title, project: nil, autoRun: false, auto: true)
        guard let id = recordingID else { return }
        if !c.attendees.isEmpty { edit(id) { $0.attendees = c.attendees } }
        autoSession = AutoSession(meetingID: id, event: c, startedAt: now)
        if autoNotify { notifyAutoStart(c.title) }
    }

    private func followNote(_ cfg: AutoRecordConfig) -> String {
        cfg.followUp == .recordOnly ? String(localized: "转录、纠错和生成纪要请手动执行。") : String(localized: "接下来自动执行：\(cfg.followUp.title)。")
    }

    /// A meeting you left is over: run the follow-up steps once, on the merged recording.
    private func finishPending() {
        guard let p = autoPending else { return }
        autoPending = nil
        guard let m = meetings.first(where: { $0.id == p.meetingID }) else { return }
        let parts = m.parts ?? 1
        let merged = parts > 1 ? String(localized: "，\(parts) 段录音已合并为一条") : ""
        edit(m.id) { $0.error = String(localized: "提示：会议已结束\(merged)。\(self.followNote(self.autoConfig))") }
        guard let last = m.autoFollowUp.flatMap(AutoFollowUp.init(rawValue:))?.lastStep else { return }
        let id = m.id
        Task { [weak self] in
            while self?.busy[id] != nil { try? await Task.sleep(nanoseconds: 500_000_000) }   // still mixing / joining
            guard let self, let cur = self.meetings.first(where: { $0.id == id }) else { return }
            self.runChain(cur, until: last)
        }
    }

    /// Keyword suggestions from the last 60 days and the next 30 days of your calendar (nothing is ticked).
    func keywordSuggestions() async -> (white: [(String, Int)], black: [(String, Int)]) {
        let cal = calendar, now = Date(), cfg = autoConfig
        let ms = (try? await offMain { cal.meetings(from: now.addingTimeInterval(-60 * 86400), to: now.addingTimeInterval(30 * 86400)) }) ?? []
        return (KeywordSuggester.whitelist(from: ms, excluding: cfg.whitelist), KeywordSuggester.blacklist(from: ms, excluding: cfg.blacklist))
    }

    private func notifyAutoStart(_ title: String, again: Bool = false) {
        let c = UNMutableNotificationContent()
        c.title = again ? String(localized: "EchoWise 已继续录音（重新入会）") : String(localized: "EchoWise 已自动开始录音")
        c.body = String(localized: "「\(title)」：最长 \(Int(autoConfig.maxMinutes)) 分钟；关闭音频时暂停，离开会议后自动停止。可在 EchoWise 里随时结束或放弃。")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

// MARK: - 批量处理

extension AppModel {
    enum BatchAction: String, CaseIterable, Identifiable {
        case transcribe = "批量转录", correct = "批量纠错", notes = "批量生成纪要"
        var id: String { rawValue }
        /// Shown to the user; the raw value stays the stable id.
        var title: String {
            switch self {
            case .transcribe: String(localized: "批量转录")
            case .correct: String(localized: "批量纠错")
            case .notes: String(localized: "批量生成纪要")
            }
        }
        var step: PipelineStep { switch self { case .transcribe: .transcribe; case .correct: .correct; case .notes: .notes } }
    }

    /// Can this meeting take part in the batch? nil = yes, else why not.
    func batchBlocker(_ m: Meeting, _ a: BatchAction) -> String? {
        if m.id == recordingID { return String(localized: "正在录音") }
        if busy[m.id] != nil { return String(localized: "有步骤正在运行") }
        if m.projectPath == nil { return String(localized: "没有所属项目") }
        switch a {
        case .transcribe: return nil
        case .correct: return FileManager.default.fileExists(atPath: m.rawTextURL.path) ? nil : String(localized: "还没有转录")
        case .notes: return FileManager.default.fileExists(atPath: m.correctedURL.path) ? nil : String(localized: "还没有完成纠错")
        }
    }

    /// One meeting at a time, in order. 纠错 opens the confirmation popup for each meeting and waits for you
    /// (确认 → next meeting; 稍后再处理 → skip to the next).
    func runBatch(_ a: BatchAction, ids: [String], kinds: [NoteKind] = [], format: ExportFormat = .md) {
        guard batch == nil, !ids.isEmpty else { return }
        batch = BatchState(action: a.title, total: ids.count)
        batchTask = Task { [weak self] in
            for (i, id) in ids.enumerated() {
                guard let self, !Task.isCancelled else { break }
                guard let m = self.meetings.first(where: { $0.id == id }), self.batchBlocker(m, a) == nil else {
                    self.batch?.skipped += 1; continue
                }
                self.batch?.index = i + 1; self.batch?.current = m.title
                switch a {
                case .transcribe: self.transcribe(m)
                case .correct: self.detect(m)
                case .notes: self.generate(m, kinds: kinds, format: format)
                }
                await self.waitIdle(id)
            }
            self?.batch = nil; self?.batchTask = nil
        }
    }

    func cancelBatch() { batchTask?.cancel(); batchTask = nil; batch = nil }

    /// Until this meeting's step (and any popup waiting for you) is finished.
    private func waitIdle(_ id: String) async {
        try? await Task.sleep(nanoseconds: 400_000_000)
        while !Task.isCancelled, runs[id] != nil || busy[id] != nil || pendingSuspects?.meetingID == id {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// 手动设置 one meeting: true = 一定自动录, false = 不录, nil = back to the rules. Re-checks right away.
    func setAutoOverride(_ m: CalendarMeeting, _ on: Bool?) {
        var c = autoConfig
        c.overrides[m.id] = on
        c.pruneOverrides()
        autoConfig = c
        if on == true {   // turning it on again records it even if it was skipped
            autoHandled.removeAll { $0 == m.id }; UserDefaults.standard.set(autoHandled, forKey: "autoHandled")
        }
        Task { await autoTick() }
    }
}
