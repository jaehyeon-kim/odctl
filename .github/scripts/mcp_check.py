"""Stand in for `claude mcp add`: connect to the server it names and call one tool.

smoke.sh puts this in the place of `claude`, so that the exact line a guide shows is
checked against the running service. It takes the arguments of `claude mcp add` that the
guides use:

    mcp add --transport <http|sse> <name> <url> [--header "Name: value"]
    mcp add <name> [-e KEY=value ...] -- <command> [argument ...]

MCP_TOOL names the tool to call and MCP_ARGUMENTS holds its arguments as JSON. It prints
the number of tools the server lists and the tool's answer. It needs `mcp>=1.24,<2`.
"""

import argparse
import asyncio
import json
import os
import sys

from mcp import ClientSession, StdioServerParameters
from mcp.client.sse import sse_client
from mcp.client.stdio import stdio_client
from mcp.client.streamable_http import streamablehttp_client


def parse(argv):
    """Read the arguments of `claude mcp add`.

    Args:
        argv: The arguments after `claude`.

    Returns:
        The options, and the command after `--` as a list, empty for a URL.
    """
    command = []
    if "--" in argv:
        split = argv.index("--")
        argv, command = argv[:split], argv[split + 1 :]
    parser = argparse.ArgumentParser(prog="claude")
    parser.add_argument("words", nargs=2, choices=["mcp", "add"])
    parser.add_argument("--transport", choices=["http", "sse"])
    parser.add_argument("name")
    parser.add_argument("url", nargs="?")
    parser.add_argument("--header", action="append", default=[])
    parser.add_argument("-e", dest="env", action="append", default=[])
    options = parser.parse_args(argv)
    if bool(options.url) == bool(command):
        parser.error("give a URL, or a command after --")
    return options, command


def connect(options, command):
    """Open the streams of the server, as a client context manager."""
    if command:
        env = {**os.environ, **dict(pair.split("=", 1) for pair in options.env)}
        return stdio_client(
            StdioServerParameters(command=command[0], args=command[1:], env=env)
        )
    headers = dict(line.split(": ", 1) for line in options.header)
    client = sse_client if options.transport == "sse" else streamablehttp_client
    return client(options.url, headers=headers)


async def check(options, command, tool, arguments):
    """Call the tool.

    Returns:
        An error message, or None when the tool answered.
    """
    async with connect(options, command) as streams:
        async with ClientSession(streams[0], streams[1]) as session:
            await session.initialize()
            tools = [t.name for t in (await session.list_tools()).tools]
            print(f"{options.name}: {len(tools)} tools")
            if tool not in tools:
                return f"no tool {tool}; the server lists {', '.join(sorted(tools))}"
            result = await session.call_tool(tool, arguments)
            print("\n".join(c.text for c in result.content if c.type == "text"))
            return f"{tool} answered with an error" if result.isError else None


options, command = parse(sys.argv[1:])
arguments = json.loads(os.environ.get("MCP_ARGUMENTS", "{}"))
sys.exit(asyncio.run(check(options, command, os.environ["MCP_TOOL"], arguments)))
