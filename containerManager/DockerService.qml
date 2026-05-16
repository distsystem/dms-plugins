pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services

Item {
    id: root

    readonly property var defaults: ({
            debounceDelay: 300,
            dockerBinary: "docker",
            shellPath: "/bin/sh"
        })

    readonly property string pluginId: "containerManager"

    // Container event actions that warrant a refresh.
    readonly property var eventActions: ["start", "stop", "die", "died", "kill", "restart", "pause", "unpause", "create", "destroy", "remove", "cleanup"]

    property bool systemdRunAvailable: false
    property bool xdgTerminalExecAvailable: false
    property bool dockerAvailable: false
    property int debounceDelay: defaults.debounceDelay
    property string dockerBinary: defaults.dockerBinary
    property string shellPath: defaults.shellPath

    readonly property var runtimes: dockerBinary.split(",").map(s => s.trim()).filter(s => s.length > 0)

    property var runtimeAvailable: ({})
    property var runtimeContainers: ({})
    property var containerRuntime: ({})

    function loadSettings() {
        const load = key => PluginService.loadPluginData(pluginId, key) || defaults[key];
        debounceDelay = load("debounceDelay");
        dockerBinary = load("dockerBinary");
        shellPath = load("shellPath");

        refresh();
    }

    Component.onCompleted: {
        loadSettings();
        initialize();
    }

    Connections {
        target: PluginService
        function onPluginDataChanged(pluginId) {
            if (pluginId === root.pluginId) {
                loadSettings();
            }
        }
    }

    function getDockerEventCommand() {
        if (runtimes.length === 0) {
            return ["sh", "-c", "exit 1"];
        }
        if (runtimes.length === 1) {
            return [runtimes[0], "events", "--format", "json", "--filter", "type=container"];
        }
        // Multiplex multiple runtimes via job control; runtimes are sanitized via split/trim
        // and never contain user-controlled metacharacters.
        const subcmds = runtimes.map(rt => `${rt} events --format json --filter type=container &`).join(" ");
        return ["sh", "-c", `${subcmds} wait`];
    }

    onDockerBinaryChanged: {
        eventsProcess.running = false;
        eventsProcess.command = getDockerEventCommand();
        eventsProcess.running = true;
    }

    property var debounceTimer: Timer {
        interval: root.debounceDelay
        running: false
        repeat: false
        onTriggered: fetchContainers()
    }

    property var eventsProcess: Process {
        command: getDockerEventCommand()
        running: false

        stdout: SplitParser {
            onRead: data => {
                try {
                    const event = JSON.parse(data);
                    const action = event.Status || event.status;
                    if (root.eventActions.includes(action)) {
                        debounceTimer.restart();
                    }
                } catch (e) {
                    console.error(`${root.pluginId}: Failed to parse event:`, e, data);
                }
            }
        }

        onRunningChanged: {
            if (!running) {
                restartTimer.start();
            }
        }
    }

    property var restartTimer: Timer {
        interval: 5000
        running: false
        repeat: false
        onTriggered: {
            if (dockerAvailable) {
                eventsProcess.running = true;
            }
        }
    }

    function initialize() {
        Proc.runCommand(`${pluginId}.systemdRunCheck`, ["which", "systemd-run"], (_, ec) => {
            systemdRunAvailable = ec === 0;
        }, 100);

        Proc.runCommand(`${pluginId}.xdgTerminalExecCheck`, ["which", "xdg-terminal-exec"], (_, ec) => {
            xdgTerminalExecAvailable = ec === 0;
        }, 100);

        refresh();
        eventsProcess.running = true;
    }

    function setRuntimeAvailable(rt, available) {
        const next = Object.assign({}, runtimeAvailable);
        next[rt] = available;
        runtimeAvailable = next;
    }

    function setRuntimeContainers(rt, list) {
        const next = Object.assign({}, runtimeContainers);
        next[rt] = list;
        runtimeContainers = next;
    }

    function refresh() {
        runtimes.forEach(rt => {
            Proc.runCommand(`${pluginId}.${rt}.check`, [rt, "info"], (_, exitCode) => {
                const available = exitCode === 0;
                setRuntimeAvailable(rt, available);
                root.dockerAvailable = runtimes.some(r => runtimeAvailable[r]);
                PluginService.setGlobalVar(pluginId, "dockerAvailable", root.dockerAvailable);
                if (available) {
                    fetchContainersFor(rt);
                } else {
                    setRuntimeContainers(rt, []);
                    publishMerged();
                }
            }, 100);
        });
    }

    function fetchContainers() {
        runtimes.forEach(rt => {
            if (runtimeAvailable[rt]) {
                fetchContainersFor(rt);
            }
        });
    }

    // Two-stage fetch: `ls -aq` for ids, then `inspect id1 id2 ...`. Avoids `sh -c` and the
    // command-substitution form `inspect $(... ls -aq)` that could fail on shells with set -e
    // when there are zero containers.
    function fetchContainersFor(rt) {
        Proc.runCommand(`${pluginId}.${rt}.ls`, [rt, "container", "ls", "-aq"], (idsOut, lsCode) => {
            if (lsCode !== 0) {
                setRuntimeContainers(rt, []);
                publishMerged();
                return;
            }
            const ids = idsOut.trim().split(/\s+/).filter(s => s.length > 0);
            if (ids.length === 0) {
                setRuntimeContainers(rt, []);
                publishMerged();
                return;
            }
            Proc.runCommand(`${pluginId}.${rt}.inspect`, [rt, "container", "inspect", ...ids], (stdout, inspectCode) => {
                let parsed = [];
                if (inspectCode === 0) {
                    try {
                        parsed = JSON.parse(stdout).map(c => parseContainer(c, rt)).filter(c => c !== null);
                    } catch (e) {
                        console.error(`${pluginId}[${rt}]: Failed to parse inspect output:`, e);
                    }
                }
                setRuntimeContainers(rt, parsed);
                publishMerged();
            }, 100);
        }, 100);
    }

    function parseContainer(container, rt) {
        try {
            const labels = container.Config?.Labels || {};
            const state = container.State?.Status || "";
            const startedAt = new Date(container.State?.StartedAt || 0).getTime();
            const finishedAt = new Date(container.State?.FinishedAt || 0).getTime();
            const lastActivity = Math.max(startedAt, finishedAt);

            const ports = [];
            const portBindings = container.NetworkSettings?.Ports || {};
            for (const [containerPort, hostBindings] of Object.entries(portBindings)) {
                (hostBindings || []).forEach(binding => {
                    if (binding.HostPort) {
                        ports.push({
                            containerPort,
                            hostPort: binding.HostPort,
                            hostIp: binding.HostIp || "0.0.0.0"
                        });
                    }
                });
            }

            return {
                id: container.Id || "",
                name: container.Name?.replace(/^\//, "") || "",
                status: `${state.charAt(0).toUpperCase() + state.slice(1)}`,
                state: state,
                image: container.Config?.Image || container.ImageName || "",
                isRunning: container.State?.Running || false,
                isPaused: container.State?.Paused || false,
                created: container.Created || "",
                lastActivity: lastActivity,
                ports: ports,
                runtime: rt,
                composeProject: labels["com.docker.compose.project"] || labels["io.podman.compose.project"] || "",
                composeService: labels["com.docker.compose.service"] || labels["io.podman.compose.service"] || "",
                composeWorkingDir: labels["com.docker.compose.project.working_dir"] || labels["io.podman.compose.project.working_dir"] || "",
                composeConfigFiles: labels["com.docker.compose.project.config_files"] || labels["io.podman.compose.project.config_files"] || "compose.yaml"
            };
        } catch (e) {
            console.error(`${pluginId}[${rt}]: Failed to parse container data:`, e, container);
            return null;
        }
    }

    function publishMerged() {
        let merged = [];
        runtimes.forEach(rt => {
            if (runtimeContainers[rt]) {
                merged = merged.concat(runtimeContainers[rt]);
            }
        });

        const statePriority = { running: 1, paused: 2 };
        merged.sort((a, b) => {
            const pa = statePriority[a.state] || 3;
            const pb = statePriority[b.state] || 3;
            if (pa !== pb) return pa - pb;
            if (a.lastActivity !== b.lastActivity) return b.lastActivity - a.lastActivity;
            return a.name.localeCompare(b.name);
        });

        const rtMap = {};
        merged.forEach(c => { if (c.id) rtMap[c.id] = c.runtime; });
        containerRuntime = rtMap;

        // Compose project key includes runtime so same-named projects on docker+podman don't collide.
        const projectMap = {};
        merged.forEach(c => {
            if (!c.composeProject) return;
            const key = `${c.runtime}:${c.composeProject}`;
            if (!projectMap[key]) {
                projectMap[key] = {
                    name: c.composeProject,
                    runtime: c.runtime,
                    containers: [],
                    runningCount: 0,
                    totalCount: 0,
                    workingDir: c.composeWorkingDir,
                    configFile: c.composeConfigFiles
                };
            }
            const p = projectMap[key];
            p.containers.push(c);
            p.totalCount++;
            if (c.isRunning) p.runningCount++;
        });

        const composeProjects = Object.values(projectMap).sort((a, b) => {
            if (a.runningCount !== b.runningCount) return b.runningCount - a.runningCount;
            return a.name.localeCompare(b.name);
        });

        const runtimesInfo = runtimes.map(rt => ({
            binary: rt,
            available: !!runtimeAvailable[rt],
            runningCount: (runtimeContainers[rt] || []).filter(c => c.isRunning).length
        }));

        PluginService.setGlobalVar(pluginId, "containers", merged);
        PluginService.setGlobalVar(pluginId, "runningContainers", merged.filter(c => c.isRunning).length);
        PluginService.setGlobalVar(pluginId, "composeProjects", composeProjects);
        PluginService.setGlobalVar(pluginId, "runtimes", runtimesInfo);
    }

    function binaryForContainer(containerId) {
        return containerRuntime[containerId] || runtimes[0] || defaults.dockerBinary;
    }

    function composeBinary(runtime) {
        return runtime || runtimes[0] || defaults.dockerBinary;
    }

    // Spawn `argv` detached, optionally wrapped in `systemd-run --user --scope` for unit isolation.
    // `opts.workingDirectory` is honored via Quickshell's exec context, never via `cd && ...`.
    function runDetached(argv, opts) {
        const cmd = (systemdRunAvailable && opts?.systemdRun) ? ["systemd-run", "--user", "--scope", "--", ...argv] : argv;
        if (opts?.workingDirectory) {
            Quickshell.execDetached({ command: cmd, workingDirectory: opts.workingDirectory });
        } else {
            Quickshell.execDetached(cmd);
        }
    }

    // Spawn `argv` inside the user's default terminal via xdg-terminal-exec. Falls through with
    // a toast if the launcher isn't installed — we don't fake a fallback because `-e` semantics
    // diverge per-terminal and would silently break.
    function runInTerminal(argv, workingDirectory) {
        if (!xdgTerminalExecAvailable) {
            ToastService.showError("xdg-terminal-exec not found. Install it (e.g. AUR: xdg-terminal-exec) to open terminals.");
            return false;
        }
        const cmd = ["xdg-terminal-exec", ...argv];
        if (workingDirectory) {
            Quickshell.execDetached({ command: cmd, workingDirectory });
        } else {
            Quickshell.execDetached(cmd);
        }
        return true;
    }

    function executeAction(containerId, action) {
        const binary = binaryForContainer(containerId);
        const commands = {
            start: [binary, "start", containerId],
            stop: [binary, "stop", containerId],
            restart: [binary, "restart", containerId],
            pause: [binary, "pause", containerId],
            unpause: [binary, "unpause", containerId]
        };
        if (!commands[action]) return false;

        runDetached(commands[action], { systemdRun: true });
        Qt.callLater(() => root.refresh());
        return true;
    }

    function executeComposeAction(workingDir, configFile, action, runtime) {
        if (!workingDir) {
            console.error(`${pluginId}: Cannot execute compose action without working directory`);
            return false;
        }
        const binary = composeBinary(runtime);

        if (action === "logs") {
            return runInTerminal([binary, "compose", "-f", configFile, "logs", "-f"], workingDir);
        }

        const composeCommands = {
            up: [binary, "compose", "-f", configFile, "up", "-d"],
            down: [binary, "compose", "-f", configFile, "down"],
            restart: [binary, "compose", "-f", configFile, "restart"],
            stop: [binary, "compose", "-f", configFile, "stop"],
            start: [binary, "compose", "-f", configFile, "start"],
            pull: [binary, "compose", "-f", configFile, "pull"]
        };
        if (!composeCommands[action]) return false;

        runDetached(composeCommands[action], { systemdRun: true, workingDirectory: workingDir });
        Qt.callLater(() => root.refresh());
        return true;
    }

    function openLogs(containerId) {
        const binary = binaryForContainer(containerId);
        runInTerminal([binary, "logs", "-f", containerId]);
    }

    function openExec(containerId) {
        const binary = binaryForContainer(containerId);
        runInTerminal([binary, "exec", "-it", containerId, shellPath]);
    }
}
