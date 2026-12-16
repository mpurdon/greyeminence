"""LLM access. Synchronous on purpose: callers run in worker threads."""

import json
import re
from typing import Protocol

import httpx

from .config import settings

_THINK = re.compile(r"<think>.*?</think>", re.S)


class LLMClient(Protocol):
    def generate(self, system: str, user: str, json_mode: bool = False) -> str: ...


class OllamaClient:
    def __init__(self, url: str, model: str, max_ctx: int, num_ctx: int | None = None):
        self.url = url.rstrip("/")
        self.model = model
        self.max_ctx = max_ctx
        self.num_ctx = num_ctx

    def generate(self, system: str, user: str, json_mode: bool = False) -> str:
        # Ollama silently drops the start of a prompt that exceeds num_ctx, so
        # size the window to the prompt (~3.5 chars/token) plus room to answer.
        if self.num_ctx is None:
            need = (len(system) + len(user)) // 3 + 4096
            num_ctx = min(self.max_ctx, max(8192, 1 << (need - 1).bit_length()))
        else:
            num_ctx = self.num_ctx
        options = {"temperature": 0.2} | ({"num_ctx": num_ctx} if num_ctx else {})
        body = {
            "model": self.model,
            "messages": [
                {"role": "system", "content": system},
                {"role": "user", "content": user},
            ],
            "stream": False,
            # Thinking models (qwen3.x) burn minutes reasoning about a summary.
            "think": False,
            "options": options,
        }
        if json_mode:
            body["format"] = "json"
        r = httpx.post(f"{self.url}/api/chat", json=body, timeout=900)
        if r.status_code == 400 and "think" in r.text:
            body.pop("think")  # model without a thinking switch
            r = httpx.post(f"{self.url}/api/chat", json=body, timeout=900)
        r.raise_for_status()
        return _THINK.sub("", r.json()["message"]["content"]).strip()


class BedrockClient:
    def __init__(self, region: str, model: str):
        import boto3

        self.client = boto3.client("bedrock-runtime", region_name=region)
        self.model = model

    def generate(self, system: str, user: str, json_mode: bool = False) -> str:
        r = self.client.invoke_model(
            modelId=self.model,
            body=json.dumps(
                {
                    "anthropic_version": "bedrock-2023-05-31",
                    "max_tokens": 4096,
                    "system": system,
                    "messages": [{"role": "user", "content": user}],
                }
            ),
        )
        return json.loads(r["body"].read())["content"][0]["text"]


def parse_json(text: str) -> dict:
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        a, b = text.find("{"), text.rfind("}")
        if a >= 0 and b > a:
            return json.loads(text[a : b + 1])
        raise


def get_client() -> LLMClient:
    if settings.llm_provider == "ollama":
        return OllamaClient(settings.ollama_url, settings.ollama_model, settings.ollama_max_ctx, settings.ollama_num_ctx)
    if settings.llm_provider == "bedrock":
        if not settings.bedrock_model:
            raise RuntimeError("BEDROCK_MODEL is not set")
        return BedrockClient(settings.bedrock_region, settings.bedrock_model)
    raise ValueError(f"Unknown LLM provider: {settings.llm_provider}")
