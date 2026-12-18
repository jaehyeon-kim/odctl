import asyncio
import json

from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client


async def main():
    """List feast-vector's tools and search through them.

    Returns:
        The error text when the tool call fails, otherwise None.
    """
    async with streamable_http_client("http://127.0.0.1:6568/mcp") as (read, write, _):
        async with ClientSession(read, write) as session:
            await session.initialize()
            for tool in (await session.list_tools()).tools:
                print(tool.name)
            result = await session.call_tool(
                "search_search_post",
                {
                    "features": ["docs:embedding", "docs:title"],
                    "query": [1.0, 0.0, 0.0],
                    "top_k": 2,
                    "api_version": 2,
                    "distance_metric": "L2",
                },
            )
            if result.isError:
                return result.content[0].text
            reply = json.loads(result.content[0].text)
            names = reply["metadata"]["feature_names"]
            print(reply["results"][names.index("title")]["values"])


error = asyncio.run(main())
if error:
    raise SystemExit(error)
