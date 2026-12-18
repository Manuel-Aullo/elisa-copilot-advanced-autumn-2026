#!/usr/bin/env bash
set -euo pipefail

event="${1:?Hook event name is required}"
mkdir -p logs

node -e '
const fs = require("node:fs");

const event = process.argv[1];
let input = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => { input += chunk; });
process.stdin.on("end", () => {
    const payload = JSON.parse(input);
    const value = (camel, snake = camel) => payload[camel] ?? payload[snake];
    const rawTimestamp = value("timestamp");
    const timestamp = rawTimestamp === undefined
        ? new Date().toISOString()
        : new Date(typeof rawTimestamp === "number" ? rawTimestamp : rawTimestamp).toISOString();
    const sessionId = value("sessionId", "session_id");
    const entry = { timestamp, event, sessionId };
    const toolName = value("toolName", "tool_name");

    if (toolName) entry.toolName = toolName;
    if (event === "sessionStart") entry.source = value("source");
    if (event === "sessionEnd") entry.reason = value("reason");
    if (event === "subagentStart" || event === "subagentStop") {
        entry.agentName = value("agentName", "agent_name");
        entry.agentDisplayName = value("agentDisplayName", "agent_display_name");
        entry.agentType = value("agentType", "agent_type");
        entry.agentId = value("agentId", "agent_id");
    }
    if (event === "errorOccurred") {
        entry.errorName = payload.error?.name;
        entry.errorContext = value("errorContext", "error_context");
        entry.recoverable = value("recoverable");
    }

    const logPath = "logs/session.log";
    const previous = fs.existsSync(logPath)
        ? fs.readFileSync(logPath, "utf8").split(/\r?\n/).filter((line) => line.trimStart().startsWith("{")).map(JSON.parse)
        : [];
    fs.appendFileSync(logPath, `${JSON.stringify(entry)}\n`);

    if (event === "sessionEnd" && sessionId) {
        const sessionEntries = previous.filter((record) => record.sessionId === sessionId);
        const starts = sessionEntries.filter((record) => record.event === "sessionStart");
        const start = starts.at(-1);
        const durationMs = start ? Date.parse(timestamp) - Date.parse(start.timestamp) : null;
        const countBy = (eventNames, property) => Object.fromEntries(
            sessionEntries.filter((record) => eventNames.includes(record.event) && record[property])
                .reduce((counts, record) => counts.set(record[property], (counts.get(record[property]) || 0) + 1), new Map())
        );
        const summary = {
            timestamp,
            event: "sessionSummary",
            sessionId,
            durationMs,
            longSession: durationMs !== null && durationMs >= 60 * 60 * 1000,
            promptCount: sessionEntries.filter((record) => record.event === "userPromptSubmitted").length,
            toolCounts: countBy(["postToolUse", "postToolUseFailure"], "toolName"),
            subagentCounts: countBy(["subagentStart"], "agentName"),
            errorCount: sessionEntries.filter((record) => ["errorOccurred", "postToolUseFailure"].includes(record.event)).length
        };
        fs.appendFileSync(logPath, `${JSON.stringify(summary)}\n`);
    }
});
' "$event" >> logs/session.log
