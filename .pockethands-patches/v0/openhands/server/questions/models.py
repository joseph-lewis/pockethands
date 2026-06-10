"""Pydantic v2 models for the structured-question contract (PRD §4).

ONE schema for every question surface — agent clarifying, ralph synthesis,
and in-loop escalation — so a question round emitted by the agent (tool call)
OR parsed from assistant text (the Phase-2.4 text-fallback parser) is validated
and re-emitted identically. The matching Dart models live at
`pockethands/lib/services/structured_questions.dart`.

This module is the DATA CONTRACT only. The `ask_user_question` tool, the
text-fallback parser, and the `answer-round` endpoint are separate tracker
items that import these models — they are intentionally NOT implemented here.

Isolation note: these are wire payloads, not authority records. The owning
`user_id` / `conversation_id` for any answer is always derived server-side
from the JWT `sub` at the endpoint layer (per §2.3) — never trusted from the
body — so we forbid extra fields to keep the payloads unspoofable at the
schema layer.
"""

from __future__ import annotations

from typing import List, Literal, Optional

from pydantic import BaseModel, ConfigDict, Field


# ─── Wire schema identifiers (PRD §4) ───────────────────────────────
QUESTION_ROUND_SCHEMA = "pockethands.question.v1"
ANSWER_ROUND_SCHEMA = "pockethands.answer.v1"

# Which surface raised the round (§4 `origin`).
# ``ralph_preflight`` is the pre-flight sweep stage (Front-Loaded Clarification
# PRD §2.1): a single batched clarification round run AFTER synthesis but BEFORE
# the first grinding iteration, so users answer once up front rather than getting
# drip-fed mid-loop interruptions.
QuestionOrigin = Literal["agent_clarify", "ralph_synthesis", "ralph_inloop", "ralph_preflight"]


class QuestionOption(BaseModel):
    """One selectable option within a :class:`Question` (§4 ``options[]``)."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    id: str = Field(min_length=1)
    label: str
    # Optional explanatory line (trade-offs / implications).
    description: Optional[str] = None


class Question(BaseModel):
    """A single question within a :class:`QuestionRound` (§4 ``questions[]``)."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    id: str = Field(min_length=1)
    # Short chip label — ≤12 chars for Claude parity (§4).
    header: str = Field(max_length=12)
    prompt: str
    multiSelect: bool = False
    options: List[QuestionOption] = Field(default_factory=list)
    # The app always renders a free-text "Other" row; this signals intent.
    allowOther: bool = True


class QuestionRound(BaseModel):
    """A ``pockethands.question.v1`` round (§4).

    ``schema_`` carries the JSON ``schema`` discriminator via an alias so it
    does not shadow pydantic's reserved ``schema`` attribute; serialise with
    ``model_dump(by_alias=True)`` to emit the wire key.
    """

    model_config = ConfigDict(extra="forbid", populate_by_name=True)

    schema_: Literal["pockethands.question.v1"] = Field(
        default=QUESTION_ROUND_SCHEMA, alias="schema"
    )
    # Correlates the matching answer round back (``qr_<uuid>``).
    round_id: str = Field(min_length=1)
    origin: QuestionOrigin
    conversation_id: str
    # Set for ``ralph_inloop`` rounds; null otherwise (§4).
    ralph_project_id: Optional[str] = None
    questions: List[Question] = Field(default_factory=list)


class Answer(BaseModel):
    """One answered question within an :class:`AnswerRound` (§4 ``answers[]``)."""

    model_config = ConfigDict(extra="forbid")

    question_id: str = Field(min_length=1)
    selected_option_ids: List[str] = Field(default_factory=list)
    # Free-text supplied when the user chose the always-present "Other" row.
    other_text: Optional[str] = None


class AnswerRound(BaseModel):
    """A ``pockethands.answer.v1`` payload (§4), posted by the app to the server.

    Correlated to its :class:`QuestionRound` by ``round_id``.
    """

    model_config = ConfigDict(extra="forbid", populate_by_name=True)

    schema_: Literal["pockethands.answer.v1"] = Field(
        default=ANSWER_ROUND_SCHEMA, alias="schema"
    )
    round_id: str = Field(min_length=1)
    answers: List[Answer] = Field(default_factory=list)


__all__ = [
    "QUESTION_ROUND_SCHEMA",
    "ANSWER_ROUND_SCHEMA",
    "QuestionOrigin",
    "QuestionOption",
    "Question",
    "QuestionRound",
    "Answer",
    "AnswerRound",
]
