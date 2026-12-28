"""Regenerate the Edge Function prompt from the local gateway."""
import json
from pathlib import Path
import server

if __name__ == "__main__":
    target = Path(__file__).resolve().parents[1] / "supabase/functions/parse/prompt.js"
    target.write_text("".join(
        f"export const {key} = {json.dumps(getattr(server, key), ensure_ascii=False)};\n"
        for key in ("SYSTEM", "STYLES", "EMOJI", "NUDGE", "TASK_SYSTEM", "PLAN_SYSTEM", "MANUAL_SYSTEM", "LIST_SYSTEM", "TRIP_SYSTEM")
    ), encoding="utf-8")
