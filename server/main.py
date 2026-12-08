
import os
import re
import logging
from contextlib import asynccontextmanager

from dotenv import load_dotenv
from fastapi import FastAPI, HTTPException, Header
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
from supabase import create_client
from openai import OpenAI
from google import genai

# Load environment variables
load_dotenv()

# Logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger("caresync")

# Supabase configuration
SUPABASE_URL = (
    os.getenv("SUPABASE_URL")
    or os.getenv("VITE_SUPABASE_URL")
)

SUPABASE_KEY = (
    os.getenv("SUPABASE_ANON_KEY")
    or os.getenv("VITE_SUPABASE_ANON_KEY")
)

# Groq configuration
GROQ_API_KEY = os.getenv("GROQ_API_KEY")
GROQ_MODEL = os.getenv(
    "GROQ_MODEL",
    "openai/gpt-oss-120b"
)

# Gemini configuration
GEMINI_API_KEY = os.getenv("GEMINI_API_KEY")
GEMINI_MODEL = os.getenv(
    "GEMINI_MODEL",
    "gemini-2.5-flash"
)

# Groq client
groq_client = (
    OpenAI(
        api_key=GROQ_API_KEY,
        base_url="https://api.groq.com/openai/v1"
    )
    if GROQ_API_KEY else None
)

# Gemini client
gemini_client = (
    genai.Client(api_key=GEMINI_API_KEY)
    if GEMINI_API_KEY else None
)


# Application lifespan
@asynccontextmanager
async def lifespan(app: FastAPI):
    logger.info("CareSync FastAPI backend started")
    yield
    logger.info("CareSync backend stopped")


app = FastAPI(
    title="CareSync API",
    version="1.0.0",
    lifespan=lifespan
)



# CORS configuration
FRONTEND_ORIGIN = os.getenv("FRONTEND_ORIGIN", "").rstrip("/")

allowed_origins = [
    "http://localhost:5174",
    "http://localhost:5173",
    "http://127.0.0.1:5174",
    "http://127.0.0.1:5173",
]

if FRONTEND_ORIGIN:
    allowed_origins.append(FRONTEND_ORIGIN)

app.add_middleware(
    CORSMiddleware,
    allow_origins=allowed_origins,
    allow_credentials=False,
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type"],
)

# Request models
class SymptomRequest(BaseModel):
    symptoms: str


class PrescriptionRequest(BaseModel):
    prescriptionId: str


# Authentication helper
def get_authenticated_user(authorization: str | None):
    if not SUPABASE_URL or not SUPABASE_KEY:
        raise HTTPException(
            status_code=503,
            detail="Supabase server configuration is missing."
        )

    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(
            status_code=401,
            detail="Please sign in first."
        )

    token = authorization.split(" ", 1)[1].strip()

    try:
        client = create_client(SUPABASE_URL, SUPABASE_KEY)

        user_response = client.auth.get_user(token)
        user = user_response.user

        if not user:
            raise HTTPException(
                status_code=401,
                detail="Invalid or expired session."
            )

        user_db = create_client(SUPABASE_URL, SUPABASE_KEY)
        user_db.postgrest.auth(token)

        return user, user_db

    except HTTPException:
        raise

    except Exception as e:
        logger.exception(
            "Supabase authentication failed: %s",
            type(e).__name__
        )
        raise HTTPException(
            status_code=401,
            detail=f"Supabase authentication error: {type(e).__name__}"
        )


# Health endpoint
@app.get("/api/health")
def health():
    return {
        "status": "ok",
        "services": {
            "groq": bool(groq_client),
            "gemini": bool(gemini_client),
            "supabase": bool(SUPABASE_URL and SUPABASE_KEY)
        }
    }


# Groq: Symptom summary
@app.post("/api/ai/symptom-summary")
def symptom_summary(
    request: SymptomRequest,
    authorization: str | None = Header(default=None)
):
    user, db = get_authenticated_user(authorization)

    if not groq_client:
        raise HTTPException(
            status_code=503,
            detail="Groq is not configured."
        )

    try:
        profile_result = (
            db.table("profiles")
            .select("role")
            .eq("id", user.id)
            .single()
            .execute()
        )

        if (
            not profile_result.data
            or profile_result.data.get("role") != "patient"
        ):
            raise HTTPException(
                status_code=403,
                detail="The symptom assistant is available to patient accounts."
            )

        symptoms = request.symptoms.strip()[:2500]

        if len(symptoms) < 8:
            raise HTTPException(
                status_code=400,
                detail="Please describe the symptoms in at least 8 characters."
            )

        response = groq_client.chat.completions.create(
            model=GROQ_MODEL,
            messages=[
                {
                    "role": "system",
                    "content": (
                        "You are a clinical intake writing assistant, not a clinician. "
                        "Do not diagnose, infer diseases, recommend treatment, "
                        "or suggest medication. Rephrase only patient-provided "
                        "facts into a neutral handoff for a licensed doctor. "
                        "Preserve uncertainty and timing. Never invent facts. "
                        "For emergency symptoms such as severe breathing difficulty, "
                        "chest pain, stroke signs, severe bleeding, or loss of "
                        "consciousness, put an urgent instruction to seek local "
                        "emergency services at the top. "
                        "Use headings: Patient-reported summary, Duration/onset, "
                        "Other details to clarify."
                    )
                },
                {
                    "role": "user",
                    "content": symptoms
                }
            ],
            max_tokens=350
        )

        summary = response.choices[0].message.content

        return {
            "model": GROQ_MODEL,
            "summary": summary or "Unable to create a summary."
        }

    except HTTPException:
        raise

    except Exception:
        logger.exception("Groq symptom summary failed")
        raise HTTPException(
            status_code=503,
            detail="The symptom summary service is temporarily unavailable."
        )



# Gemini Primary + Groq Fallback: Prescription explanation
@app.post("/api/ai/prescription-explanation")
def prescription_explanation(
    request: PrescriptionRequest,
    authorization: str | None = Header(default=None)
):
    user, db = get_authenticated_user(authorization)

    prescription_id = request.prescriptionId.strip()

    if not re.fullmatch(r"[0-9a-f-]{36}", prescription_id, re.I):
        raise HTTPException(
            status_code=400,
            detail="Select a valid prescription."
        )

    try:
        # Verify that this prescription belongs to the logged-in patient
        result = (
            db.table("prescriptions")
            .select(
                "id,patient_id,diagnosis,medicines,lab_tests,"
                "follow_up_date,doctor_notes,created_at"
            )
            .eq("id", prescription_id)
            .eq("patient_id", user.id)
            .single()
            .execute()
        )

        prescription = result.data

        if not prescription:
            raise HTTPException(
                status_code=404,
                detail="Prescription not found or access denied."
            )

        safe_record = {
            "diagnosis": prescription.get("diagnosis"),
            "medicines": prescription.get("medicines") or [],
            "lab_tests": prescription.get("lab_tests") or "",
            "follow_up_date": prescription.get("follow_up_date") or "",
            "doctor_notes": prescription.get("doctor_notes") or ""
        }

        prompt = (
            "Explain this doctor's existing prescription in plain language. "
            "Do not change, add, infer, or recommend medicines or doses. "
            "Do not provide a diagnosis beyond repeating the doctor's recorded "
            "diagnosis. Tell the patient to ask their doctor or pharmacist about "
            "unclear instructions, side effects, allergies, missed doses, or changes. "
            "If a field is blank, say it was not specified. "
            "Use headings: What the doctor recorded, Medicine instructions "
            "(repeat exactly), Tests and follow-up, Questions to ask your doctor. "
            "This is an explanation only, not medical advice.\n\n"
            f"Prescription data:\n{safe_record}"
        )

        # 1. Try Gemini first
        if gemini_client:
            try:
                response = gemini_client.models.generate_content(
                    model=GEMINI_MODEL,
                    contents=prompt
                )

                if response.text:
                    logger.info("Prescription explanation generated using Gemini")

                    return {
                        "provider": "gemini",
                        "model": GEMINI_MODEL,
                        "explanation": response.text
                    }

                raise ValueError("Gemini returned an empty response.")

            except Exception:
                logger.exception(
                    "Gemini unavailable. Switching to Groq fallback."
                )
        else:
            logger.warning(
                "Gemini is not configured. Switching to Groq fallback."
            )

        # 2. Automatically use Groq if Gemini fails
        if groq_client:
            try:
                response = groq_client.chat.completions.create(
                    model=GROQ_MODEL,
                    messages=[
                        {
                            "role": "system",
                            "content": (
                                "You explain existing doctor prescriptions in "
                                "plain language. Do not diagnose, change, add, "
                                "infer, or recommend medicines or doses. Repeat "
                                "medicine instructions exactly as recorded. "
                                "If information is missing, say it was not specified. "
                                "Tell patients to ask their doctor or pharmacist "
                                "about unclear instructions, side effects, allergies, "
                                "missed doses, or changes. This is an explanation "
                                "only, not medical advice. Use headings: What the "
                                "doctor recorded, Medicine instructions "
                                "(repeat exactly), Tests and follow-up, "
                                "Questions to ask your doctor."
                            )
                        },
                        {
                            "role": "user",
                            "content": prompt
                        }
                    ],
                    max_tokens=700
                )

                explanation = response.choices[0].message.content

                if explanation:
                    logger.info(
                        "Prescription explanation generated using Groq fallback"
                    )

                    return {
                        "provider": "groq",
                        "model": GROQ_MODEL,
                        "fallback": True,
                        "explanation": explanation
                    }

                raise ValueError("Groq returned an empty response.")

            except Exception:
                logger.exception("Groq prescription fallback failed")

        # 3. Both providers failed
        raise HTTPException(
            status_code=503,
            detail=(
                "Prescription explanation is temporarily unavailable. "
                "Please try again later."
            )
        )

    except HTTPException:
        raise

    except Exception:
        logger.exception("Prescription explanation endpoint failed")

        raise HTTPException(
            status_code=503,
            detail="Unable to process the prescription right now."
        )
