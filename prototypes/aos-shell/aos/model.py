"""Provider-neutral model client (UN-039): any OpenAI-compatible endpoint; default a local LM Studio. Optional.

The base address may end in /v1 (the Z8's does: http://10.0.0.207:8080/v1 — infrastructure 2026-12-05, CFG-1297) or not
(LM Studio's http://127.0.0.1:1234): both reach /v1/models and /v1/chat/completions. With a key, every request carries
`Authorization: Bearer <key>`; the key is held for this client's life only and never logged or shown. Of an answer only
`content` is returned — a model's thinking (`reasoning_content`, the Z8's Qwen) stays with the model.
"""
import json
import urllib.error
import urllib.request


def build_request(messages, model, temperature=0.4, max_tokens=None):
    body = {"model": model, "messages": messages, "temperature": temperature, "stream": False}
    if max_tokens:
        body["max_tokens"] = max_tokens   # a reasoning model thinks first: room for the thought and the answer
    return body


def base_of(url):
    """The address without a trailing slash or /v1, so the paths below can be appended either way."""
    u = (url or "").strip().rstrip("/")
    return u[:-3] if u.lower().endswith("/v1") else u


class ModelClient:
    def __init__(self, base_url, model, timeout=20.0, key=None):
        self.base_url, self.model, self.timeout, self._key = base_of(base_url), model, timeout, key

    def _request(self, path, data=None):
        headers = {"Content-Type": "application/json"} if data is not None else {}
        if self._key:
            headers["Authorization"] = f"Bearer {self._key}"
        return urllib.request.Request(self.base_url + path, data=data, headers=headers)

    def available(self):
        try:
            with urllib.request.urlopen(self._request("/v1/models"), timeout=min(self.timeout, 1.0)) as r:
                return r.status == 200
        except (urllib.error.URLError, OSError, ValueError):
            return False

    def list_models(self):
        """The model ids the endpoint serves; a refusal (401, 403) or a dead host raises (urllib's HTTPError / URLError)."""
        with urllib.request.urlopen(self._request("/v1/models"), timeout=min(self.timeout, 5.0)) as r:
            data = json.loads(r.read()).get("data") or []
        return [m["id"] for m in data if isinstance(m, dict) and isinstance(m.get("id"), str)]

    def models(self):
        """The model ids the endpoint serves ([] when it does not answer or refuses)."""
        try:
            return self.list_models()
        except (urllib.error.URLError, OSError, ValueError, AttributeError):
            return []

    def chat(self, messages, max_tokens=None):
        body = json.dumps(build_request(messages, self.model, max_tokens=max_tokens)).encode()
        with urllib.request.urlopen(self._request("/v1/chat/completions", body), timeout=self.timeout) as r:
            return json.loads(r.read())["choices"][0]["message"]["content"] or ""
