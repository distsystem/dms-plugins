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
            terminalApp: "alacritty --hold",
            shellPath: "/bin/sh"
        })

    readonly property string pluginId: "containerManager"

    property bool systemdRunAvailable: false
    property bool dockerAvailable: false
    property int debounceDelay: defaults.debounceDelay
    property string dockerBinary: defaults.dockerBinary
    property string terminalApp: defaults.terminalApp
    property string shellPath: defaults.shellPath

    // Parsed list of runtime binaries (comma-separated dockerBinary value).
    readonly property var runtimes: dockerBinary.split(",").map(s => s.trim()).filter(s => s.length > 0)

    property var runtimeAvailable: ({})
    property var runtimeContainers: ({})
    property var containerRuntime: ({})

    function loadSettings() {
        const load = key => PluginService.loadPluginData(pluginId, key) || defaults[key];
        debounceDelay = load("debounceDelay");
        dockerBinary = load("dockerBinary");
        terminalApp = load("terminalApp");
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
        // Multiplex multiple runtimes' event streams into one stdout via shell job control.
        // `wait` keeps the parent alive as long as any child is still streaming.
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

                    if (["start", "stop", "die", "died", "kill", "restart", "pause", "unpause", "create", "destroy", "remove", "cleanup"].includes(action)) {
                        console.log(`DockerManager: Container event detected - ${action}`);
                        debounceTimer.restart();
                    }
                } catch (e) {
                    console.error("DockerManager: Failed to parse event:", e, data);
                }
            }
        }

        onRunningChanged: {
            if (!running) {
                console.log("DockerManager: events process not running");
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
                console.log("DockerManager: Attempting to restart events listener...");
                eventsProcess.running = true;
            }
        }
    }

    function initialize() {
        Proc.runCommand(`${pluginId}.systemdRunCheck`, ["which", "systemd-run"], (stdout, exitCode) => {
            systemdRunAvailable = exitCode === 0;
        }, 100);

        refresh();

        eventsProcess.running = true;
    }

    function refresh() {
        runtimes.forEach(rt => {
            Proc.runCommand(`${pluginId}.${rt}.check`, [rt, "info"], (stdout, exitCode) => {
                const available = exitCode === 0;
                const nextAvail = Object.assign({}, runtimeAvailable);
                nextAvail[rt] = available;
                runtimeAvailable = nextAvail;
                root.dockerAvailable = runtimes.some(r => runtimeAvailable[r]);
                PluginService.setGlobalVar(pluginId, "dockerAvailable", root.dockerAvailable);
                if (available) {
                    fetchContainersFor(rt);
                } else {
                    const nextContainers = Object.assign({}, runtimeContainers);
                    nextContainers[rt] = [];
                    runtimeContainers = nextContainers;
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

    function fetchContainersFor(rt) {
        Proc.runCommand(`${pluginId}.${rt}.inspect`, ["sh", "-c", `${rt} container inspect $(${rt} container ls -aq)`], (stdout, exitCode) => {
            let parsed = [];
            if (exitCode === 0) {
                try {
                    parsed = JSON.parse(stdout).map(c => parseContainer(c, rt)).filter(c => c !== null);
                } catch (e) {
                    console.error(`DockerManager[${rt}]: Failed to parse inspect output:`, e);
                }
            }
            const nextContainers = Object.assign({}, runtimeContainers);
            nextContainers[rt] = parsed;
            runtimeContainers = nextContainers;
            publishMerged();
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
                if (hostBindings && hostBindings.length > 0) {
                    hostBindings.forEach(binding => {
                        const hostPort = binding.HostPort;
                        const hostIp = binding.HostIp || "0.0.0.0";
                        if (hostPort) {
                            ports.push({
                                containerPort: containerPort,
                                hostPort: hostPort,
                                hostIp: hostIp
                            });
                        }
                    });
                }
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
            console.error(`DockerManager[${rt}]: Failed to parse container data:`, e, container);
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

        merged.sort((a, b) => {
            const priority = {
                running: 1,
                paused: 2,
                default: 3
            };
            const aPriority = priority[a.state] || priority.default;
            const bPriority = priority[b.state] || priority.default;
            if (aPriority !== bPriority)
                return aPriority - bPriority;
            if (a.lastActivity !== b.lastActivity)
                return b.lastActivity - a.lastActivity;
            return a.name.localeCompare(b.name);
        });

        // Build containerId -> runtime map for action routing.
        const rtMap = {};
        merged.forEach(c => {
            if (c.id) rtMap[c.id] = c.runtime;
        });
        containerRuntime = rtMap;

        // Group compose containers; key by `${runtime}:${project}` so projects with the same
        // name on different runtimes don't collide.
        const projectMap = {};
        merged.forEach(container => {
            if (container.composeProject) {
                const key = `${container.runtime}:${container.composeProject}`;
                if (!projectMap[key]) {
                    projectMap[key] = {
                        name: container.composeProject,
                        runtime: container.runtime,
                        containers: [],
                        runningCount: 0,
                        totalCount: 0,
                        workingDir: container.composeWorkingDir,
                        configFile: container.composeConfigFiles
                    };
                }
                projectMap[key].containers.push(container);
                projectMap[key].totalCount++;
                if (container.isRunning) {
                    projectMap[key].runningCount++;
                }
            }
        });

        const composeProjects = Object.values(projectMap).sort((a, b) => {
            if (a.runningCount !== b.runningCount)
                return b.runningCount - a.runningCount;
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

    function executeAction(containerId, action) {
        const binary = binaryForContainer(containerId);
        const commands = {
            start: [binary, "start", containerId],
            stop: [binary, "stop", containerId],
            restart: [binary, "restart", containerId],
            pause: [binary, "pause", containerId],
            unpause: [binary, "unpause", containerId]
        };

        if (commands[action]) {
            const cmdArray = systemdRunAvailable ? ["systemd-run", "--user", "--scope", "--", ...commands[action]] : commands[action];
            Quickshell.execDetached(cmdArray);
            Qt.callLater(() => {
                root.refresh();
            });
            return true;
        }
        return false;
    }

    function executeComposeAction(workingDir, configFile, action, runtime) {
        if (!workingDir) {
            console.error("DockerManager: Cannot execute compose action without working directory");
            return false;
        }

        const binary = runtime || runtimes[0] || defaults.dockerBinary;

        const composeCommands = {
            up: [binary, "compose", "-f", configFile, "up", "-d"],
            down: [binary, "compose", "-f", configFile, "down"],
            restart: [binary, "compose", "-f", configFile, "restart"],
            stop: [binary, "compose", "-f", configFile, "stop"],
            start: [binary, "compose", "-f", configFile, "start"],
            pull: [binary, "compose", "-f", configFile, "pull"],
            logs: null
        };

        if (action === "logs") {
            const cmd = `cd "${workingDir}" && ${binary} compose -f ${configFile} logs -f`;
            Quickshell.execDetached(["sh", "-c", `${terminalApp} -e sh -c '${cmd}'`]);
            return true;
        }

        if (composeCommands[action]) {
            const cmd = ["sh", "-c", `cd "${workingDir}" && ${composeCommands[action].join(" ")}`];
            const cmdArray = systemdRunAvailable ? ["systemd-run", "--user", "--scope", "--", ...cmd] : cmd;
            Quickshell.execDetached(cmdArray);
            Qt.callLater(() => {
                root.refresh();
            });
            return true;
        }
        return false;
    }

    function openLogs(containerId) {
        const binary = binaryForContainer(containerId);
        Quickshell.execDetached(["sh", "-c", terminalApp + " -e " + binary + " logs -f " + containerId]);
    }

    function openExec(containerId) {
        const binary = binaryForContainer(containerId);
        Quickshell.execDetached(["sh", "-c", terminalApp + " -e " + binary + " exec -it " + containerId + " " + shellPath]);
    }
}
