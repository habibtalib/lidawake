import Foundation

/// Snapshot of LidAwake's state, as shown by the app, CLI, MCP server and widget.
public struct Status: Codable, Equatable, Sendable {
    public var sleepDisabled: Bool
    public var permissionInstalled: Bool
    public var session: Session?
    public var battery: BatteryStatus
    /// The Mac's thermal state (nil in payloads from older versions).
    public var thermal: ThermalLevel?

    public init(sleepDisabled: Bool, permissionInstalled: Bool, session: Session?, battery: BatteryStatus,
                thermal: ThermalLevel? = nil) {
        self.sleepDisabled = sleepDisabled
        self.permissionInstalled = permissionInstalled
        self.session = session
        self.battery = battery
        self.thermal = thermal
    }

    public func remaining(now: Date = Date()) -> TimeInterval? {
        session?.deadline.map { $0.timeIntervalSince(now) }
    }

    /// One readable paragraph.
    public func summary(now: Date = Date()) -> String {
        var lines: [String] = []
        if sleepDisabled {
            var line = "ON: the Mac stays awake with the lid closed"
            if let left = remaining(now: now) { line += " (\(Duration.format(left)) left)" }
            lines.append(line + ".")
            if let floor = session?.batteryFloor { lines.append("Turns off on battery at \(floor)% or lower.") }
            if let origin = session?.origin { lines.append("Started from: \(origin.rawValue).") }
        } else {
            lines.append("OFF: the Mac sleeps normally when the lid closes.")
            if AgentPause.load() != nil {
                lines.append("Agent mode is paused because you turned it off; it can turn on again after Claude Code has been quiet for \(AgentPause.rearmMinutes(AutoRules.load())) min.")
            }
        }
        if let percent = battery.percent {
            lines.append("Battery: \(percent)%\(battery.onAC ? " (charging / on AC)" : " (on battery)").")
        }
        if let thermal, thermal >= .serious { lines.append("The Mac is running hot (\(thermal.rawValue)).") }
        if !permissionInstalled { lines.append("Permission not installed: run `lidawake install-permission`.") }
        return lines.joined(separator: "\n")
    }
}

/// The one place that changes state. Every front end (app, CLI, MCP, widget via the app) calls this.
public enum Controller {
    public static func status() -> Status {
        let disabled = PowerState.isSleepDisabled()
        return Status(sleepDisabled: disabled,
                      permissionInstalled: SudoersRule.isInstalled(),
                      session: disabled ? SessionStore.load() : nil,
                      battery: Battery.current(),
                      thermal: ThermalLevel.current())
    }

    public static func turnOn(minutes: Int? = nil, batteryFloor: Int? = nil, origin: Origin) throws -> Status {
        try PowerState.setSleepDisabled(true)
        AgentPause.save(nil)
        try SessionStore.save(Session(minutes: minutes, batteryFloor: batteryFloor, origin: origin))
        Signal.post(.changed)
        return status()
    }

    /// `manual`: you turned it off (app, CLI, MCP, Clausium), so agent mode pauses until agents have been quiet.
    /// The rules turning it off pass `false`.
    public static func turnOff(manual: Bool = true) throws -> Status {
        try PowerState.setSleepDisabled(false)
        try SessionStore.save(nil)
        if manual, AutoRules.load().agentMode { AgentPause.save(Date()) }
        Signal.post(.changed)
        return status()
    }

    /// Gathers the activity the rules look at. `networkDownSince` comes from the caller's internet monitor; thermal state is read here.
    public static func snapshot(networkDownSince: Date? = nil) -> ActivitySnapshot {
        ActivitySnapshot(lastTranscriptWrite: TranscriptScanner.lastWrite(),
                         store: ActivityStore.load(),
                         userIdleSeconds: UserIdle.seconds(),
                         networkDownSince: networkDownSince,
                         thermal: ThermalLevel.current())
    }

    /// Applies the timer, battery floor and auto rules once, switching sleep on or off as needed.
    /// Returns the decision it acted on, or nil when nothing changed.
    @discardableResult
    public static func enforce(rules: AutoRules = AutoRules.load(), networkDownSince: Date? = nil,
                               agentBatteryFloor: Int? = nil, now: Date = Date()) -> Guard.Decision? {
        let disabled = PowerState.isSleepDisabled()
        // Sleep can be disabled outside LidAwake (plain pmset); treat that as a manual session from now.
        var session = disabled ? SessionStore.load() : nil
        if disabled && session == nil {
            session = Session(startedAt: now, origin: .cli)
            try? SessionStore.save(session)
        }
        let activity = snapshot(networkDownSince: networkDownSince)
        var pausedAt = AgentPause.load()
        if let p = pausedAt {
            let quiet = activity.lastAgentActivity(at: now).map { now.timeIntervalSince($0) } ?? .infinity
            // Lift the pause after a break in the agents' work, or if agent mode was switched off meanwhile.
            if !rules.agentMode || AgentPause.shouldLift(quietFor: min(quiet, now.timeIntervalSince(p)), rules: rules) {
                AgentPause.save(nil)
                pausedAt = nil
            }
        }
        let decision = Guard.evaluate(session: session, battery: Battery.current(), activity: activity,
                                      rules: rules, batteryFloor: agentBatteryFloor, pausedAt: pausedAt, now: now)
        switch decision {
        case .keep:
            return nil
        case .turnOff:
            return (try? turnOff(manual: false)) != nil ? decision : nil
        case .turnOn:
            return (try? turnOn(batteryFloor: agentBatteryFloor, origin: .agent)) != nil ? decision : nil
        }
    }

    // MARK: Agent keepalive

    /// Holds the Mac awake for `minutes` on behalf of an agent, turning sleep off if needed.
    public static func keepalive(minutes: Int, reason: String, source: ActivityStore.Source) throws -> Status {
        try ActivityStore.update { $0.hold(reason: reason, minutes: minutes, source: source) }
        Signal.post(.activity)
        if !PowerState.isSleepDisabled() { return try turnOn(origin: source == .mcp ? .mcp : .cli) }
        return status()
    }

    /// Ends a keepalive (or all of them when `reason` is nil). The rules decide from here on.
    public static func release(reason: String?) throws -> Status {
        try ActivityStore.update { $0.release(reason: reason) }
        Signal.post(.activity)
        return status()
    }

    /// A Claude Code hook ping.
    public static func recordHook(session id: String, done: Bool) throws {
        try ActivityStore.update { $0.ping(session: id, source: .hook, done: done) }
        Signal.post(.activity)
    }
}
