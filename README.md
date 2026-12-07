# CareSync — Real-Time Doctor Appointment & Prescription Management

Responsive React + Vite + Tailwind frontend, Supabase Auth/PostgreSQL/Realtime backend, plus a Node/Express API integrating **two separate LLM providers**.

## Technology
- Frontend: React 18, Vite, Tailwind CSS, Lucide React
- Core backend/data: Supabase Auth, PostgreSQL, RLS and Realtime
- AI backend: Node.js + Express
- LLM 1: OpenAI Responses API, default model `gpt-6-luna` — patient symptom text is converted into a neutral doctor handoff summary
- LLM 2: Google Gemini API, default model `gemini-3.8-flash` — explains the patient's existing doctor-issued prescription in plain language

## Included features
- Patient, doctor and admin workspaces with Supabase authentication
- Verified doctor directory, live slot availability, atomic booking and daily queue tokens
- Live appointment status and queue updates
- Prescription creation, patient prescription vault and print/PDF output
- Doctor profile/schedule editor, patient history, admin verification and overview
- **AI Health Tools** page using both OpenAI and Gemini through the backend
- Booking modal's **Summarize with GPT** action; the patient can review/edit the summary before booking, and it becomes the appointment's symptom note
- Server-side auth verification, request validation, rate limiting, CORS and security headers

## Requirements
- Node.js 20 LTS recommended (Node 18.18+ may work depending on SDK versions)
- Supabase project
- OpenAI API key and Google AI Studio/Gemini API key (each provider may require billing/usage setup)

## Setup

### 1. Install dependencies
```bash
npm install
```

### 2. Configure Supabase database
1. Create a Supabase project.
2. Open **SQL Editor** and run the complete `supabase/schema.sql`.
3. In **Project Settings → API**, copy the Project URL and anon/publishable key.
4. Do not use a service-role key in this project or expose one in the browser.

### 3. Configure environment variables
Copy `.env.example` to `.env` in the project root and fill all values:

```env
VITE_SUPABASE_URL=https://YOUR_PROJECT_ID.supabase.co
VITE_SUPABASE_ANON_KEY=YOUR_SUPABASE_ANON_OR_PUBLISHABLE_KEY
SUPABASE_URL=https://YOUR_PROJECT_ID.supabase.co
SUPABASE_ANON_KEY=YOUR_SUPABASE_ANON_OR_PUBLISHABLE_KEY
OPENAI_API_KEY=your_openai_api_key
OPENAI_MODEL=gpt-6-luna
GEMINI_API_KEY=your_google_ai_studio_api_key
GEMINI_MODEL=gemini-3.8-flash
APP_ORIGIN=http://localhost:5173
PORT=8787
```

The `VITE_` values are used by the browser. The non-`VITE_` provider keys are read only by the Express server. Never add `VITE_` to OpenAI/Gemini secrets. Keep `.env` private and never commit it.

Get provider keys from:
- OpenAI: https://platform.openai.com/api-keys
- Google AI Studio: https://aistudio.google.com/app/apikey

Model IDs can be changed in `.env` to another model enabled for your provider account. Defaults are documented in the official model catalogs linked below.

### 4. Run frontend and backend together
```bash
npm run dev:all
```
- Frontend: http://localhost:5173
- Backend health check: http://localhost:8787/api/health

Alternatively, use two terminals:
```bash
npm run server
```
```bash
npm run dev
```

### 5. Create accounts and test
1. Register as a doctor and complete the professional profile.
2. Register an admin, then promote it in Supabase SQL Editor (replace the email):
   ```sql
   update public.profiles set role = 'admin' where email = 'admin@example.com';
   ```
3. Sign in as admin and verify the doctor.
4. Sign in as a patient, find the verified doctor and book a slot. Try **Summarize with GPT** in the symptoms box.
5. In a second browser window, sign in as the doctor and confirm the appointment appears live. Start consultation and issue a prescription.
6. Return to the patient account, open **AI health tools**, select the new prescription and choose **Explain my prescription** to call Gemini.

## API endpoints
- `GET /api/health` — shows whether required services are configured (never returns keys)
- `POST /api/ai/symptom-summary` — authenticated patient only; body `{ "symptoms": "..." }`; calls OpenAI
- `POST /api/ai/prescription-explanation` — authenticated patient only; body `{ "prescriptionId": "uuid" }`; fetches only that patient's prescription under Supabase RLS and calls Gemini

Both AI endpoints require `Authorization: Bearer <Supabase access token>`. The prescription endpoint does not accept arbitrary prescription text from the browser; it loads the selected record using the caller's Supabase JWT and RLS. AI prompts explicitly prohibit diagnosis, medication changes and treatment recommendations.

## Real-time test across two browser tabs
1. Patient tab books an appointment.
2. Doctor tab's queue should update without refresh.
3. Doctor starts consultation; patient status updates.
4. Doctor submits prescription; patient prescription vault updates.

## Safety and production hardening
- This is a student project foundation, not a clinically validated or production-certified medical system. Do not use real patient data until a security, privacy, regulatory and clinical review is completed.
- The LLM features are administrative explanation/summarization only. They do not diagnose, triage, prescribe or change clinician instructions. A generated summary must be reviewed by the patient/doctor.
- Avoid sending names, email, phone, identifiers or unnecessary sensitive details to model providers. Obtain informed consent and review each provider's data retention/processing terms before any real health data is sent.
- For real deployment, add HTTPS, strict origin configuration, durable per-user quotas, audit logs, monitoring, backups, secret management, account MFA, retention/deletion controls, and provider data-processing agreements where required.
- `APP_ORIGIN` is configured for local development. Set it to the exact production frontend origin before deployment.
- No service-role key is used by the AI API. Requests use the signed-in user's Supabase JWT so database RLS remains in force.
- Payment gateway processing, email/SMS delivery and external EHR integration are not implemented.

## Official model/API references
- OpenAI models: https://developers.openai.com/api/docs/models
- OpenAI Responses API: https://developers.openai.com/api/docs/guides/text
- Gemini models: https://ai.google.dev/gemini-api/docs/models
- Gemini API: https://ai.google.dev/gemini-api/docs
