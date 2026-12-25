"""Ask the model server on the host one question, from inside a container.

LLM_BASE_URL and LLM_MODEL are set in every service that runs your code and calls
a model server on the host, so the code reads the address and the model from the
environment. It uses only the standard library, so it runs in any of those
containers that has Python, and it is the body an Airflow task would have.
"""

import json
import os
import urllib.request


def ask(question: str) -> str:
    """Send one chat message to the OpenAI-compatible server and return the reply."""
    request = urllib.request.Request(
        os.environ["LLM_BASE_URL"].rstrip("/") + "/chat/completions",
        data=json.dumps(
            {
                "model": os.environ["LLM_MODEL"],
                "messages": [{"role": "user", "content": question}],
            }
        ).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=120) as response:
        return json.load(response)["choices"][0]["message"]["content"]


if __name__ == "__main__":
    print(ask("Say hello in five words."))
