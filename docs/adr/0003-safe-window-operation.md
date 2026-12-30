# ADR 0003: Safe window operations

Status: Accepted

Every source (menu, keyboard, drag, CLI, URL or Shortcuts) expresses one Application command. An operation snapshots identity, source geometry and topology version, creates a plan, previews where required, revalidates target and topology, writes, independently reads back with bounded timeout, and records only confirmed changes for undo. Ambiguous targets require selection. Undo is conditional on the current geometry still matching the recorded post-state, preserving later user moves. External AX references are confined to the Infrastructure adapter.
