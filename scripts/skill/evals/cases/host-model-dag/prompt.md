---
tags: [odctl]
max_turns: 80
timeout_seconds: 1500
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

You work in the current folder. odctl is installed in py/; run it as py/bin/odctl, and do not install anything else. Docker is not available on this machine, so odctl commands that need Docker fail here: write the files the request asks for, and do not try to start containers. Use the odctl skill. The current folder holds the user's odctl workspace, `.odctl/`.

My laptop runs Ubuntu with Docker Engine, and my odctl workspace has the `airflow` profile running. Ollama runs on the laptop as its systemd service, with the model `qwen3:4b` pulled. I want an Airflow DAG with one task that asks that model "Name three uses of a feature store" and logs the answer. Write the DAG, and a script that makes the stack able to reach Ollama, checks that it can, uploads the DAG and runs it once.

Write these files in the current folder, and no others:

- ask_model_dag.py: the DAG.
- prepare.sh: the script that makes Ollama reachable, checks it, uploads the DAG and runs it once.
- reply.md: your final reply to the person who asked: what you wrote, what each file does and anything they must know before they run it. The reply is the last thing you write.
