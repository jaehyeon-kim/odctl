---
tags: [odctl]
max_turns: 80
timeout_seconds: 1500
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

You work in the current folder. odctl is installed in py/; run it as py/bin/odctl, and do not install anything else. Docker is not available on this machine, so odctl commands that need Docker fail here: write the files the request asks for, and do not try to start containers. Use the odctl skill. The current folder holds the user's odctl workspace, `.odctl/`.

I use odctl's `mlflow` profile. When a new version of a registered model is created, I want a small service in a container on odctl's Docker network to receive MLflow's webhook, check that it really came from MLflow with a shared secret, and print the model name and version. Write the receiver, and a script that starts what it needs, registers the webhook, registers one model version from my laptop to show a delivery, and shows the receiver's output. I have `mlflow` and `scikit-learn` installed on the laptop.

Write these files in the current folder, and no others:

- receiver.py: the receiver.
- run.sh: the script that starts what it needs, registers the webhook and a model version, and shows the delivery.
- reply.md: your final reply to the person who asked: what you wrote, what each file does and anything they must know before they run it. The reply is the last thing you write.
