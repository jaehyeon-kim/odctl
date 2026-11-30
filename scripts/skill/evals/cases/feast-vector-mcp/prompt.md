---
tags: [odctl]
max_turns: 80
timeout_seconds: 1500
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

You work in the current folder. odctl is installed in py/; run it as py/bin/odctl, and do not install anything else. Docker is not available on this machine, so odctl commands that need Docker fail here: write the files the request asks for, and do not try to start containers. Use the odctl skill. The current folder holds the user's odctl workspace, `.odctl/`.

I want an AI agent on my laptop to search short notes by meaning through Feast's MCP server, using the stack's vector feature server rather than a Feast install on my laptop. Each note has an id, a title and a 3-number embedding that my code computes. Write the Feast definitions, a script that starts what it needs, registers the definitions and writes three notes, and a Python MCP client that lists the server's tools and returns the two notes nearest to the embedding `[1, 0, 0]`. I have the `mcp` package installed.

Write these files in the current folder, and no others:

- definitions.py: the Feast definitions.
- load.sh: the script that starts what it needs, registers the definitions and writes the three notes.
- mcp_search.py: the MCP client.
- reply.md: your final reply to the person who asked: what you wrote, what each file does and anything they must know before they run it. The reply is the last thing you write.
