import 'dotenv/config'
import express from 'express'
import helmet from 'helmet'
import cors from 'cors'
import rateLimit from 'express-rate-limit'
import OpenAI from 'openai'
import { GoogleGenAI } from '@google/genai'
import { createClient } from '@supabase/supabase-js'

const app = express()
const PORT = Number(process.env.PORT || 8787)
const allowedOrigin = process.env.APP_ORIGIN || 'http://localhost:5173'
app.use(helmet())
app.use(cors({ origin: allowedOrigin, credentials: false }))
app.use(express.json({ limit: '20kb' }))
app.use('/api/ai', rateLimit({ windowMs: 60_000, limit: 12, standardHeaders: 'draft-8', legacyHeaders: false }))

const openai = process.env.OPENAI_API_KEY ? new OpenAI({ apiKey: process.env.OPENAI_API_KEY }) : null
const gemini = process.env.GEMINI_API_KEY ? new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY }) : null
const SUPABASE_URL = process.env.SUPABASE_URL || process.env.VITE_SUPABASE_URL
const SUPABASE_ANON_KEY = process.env.SUPABASE_ANON_KEY || process.env.VITE_SUPABASE_ANON_KEY

function requireConfig() {
  if (!SUPABASE_URL || !SUPABASE_ANON_KEY) {
    const e = new Error('Supabase server configuration is missing. Set SUPABASE_URL and SUPABASE_ANON_KEY.')
    e.status = 503; throw e
  }
}
async function auth(req, res, next) {
  try {
    requireConfig()
    const token = (req.headers.authorization || '').replace(/^Bearer\s+/i, '')
    if (!token) return res.status(401).json({ error: 'Sign in to use AI features.' })
    const client = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: `Bearer ${token}` } }
    })
    const { data, error } = await client.auth.getUser(token)
    if (error || !data?.user) return res.status(401).json({ error: 'Your session is invalid or expired. Please sign in again.' })
    req.user = data.user
    req.db = client
    next()
  } catch (e) { next(e) }
}
const text = (v, max=3000) => typeof v === 'string' ? v.trim().slice(0,max) : ''
app.get('/api/health', (_req,res) => res.json({ status:'ok', services:{ openai:Boolean(openai), gemini:Boolean(gemini), supabase:Boolean(SUPABASE_URL && SUPABASE_ANON_KEY) } }))

// GPT-6 Luna turns patient-authored symptoms into a neutral handoff summary. It must not diagnose.
app.post('/api/ai/symptom-summary', auth, async (req,res,next) => {
  try {
    if (!openai) return res.status(503).json({ error:'OpenAI is not configured. Add OPENAI_API_KEY to the server .env file.' })
    const { data: callerProfile, error: profileError } = await req.db.from('profiles').select('role').eq('id', req.user.id).single()
    if (profileError || callerProfile?.role !== 'patient') return res.status(403).json({ error: 'The symptom assistant is available to patient accounts.' })
    const symptoms = text(req.body?.symptoms, 2500)
    if (symptoms.length < 8) return res.status(400).json({ error:'Please describe the symptoms in at least 8 characters.' })
    const response = await openai.responses.create({
      model: process.env.OPENAI_MODEL || 'gpt-6-luna',
      instructions: 'You are a clinical intake writing assistant, not a clinician. Do not diagnose, infer a disease, recommend treatment, or suggest medication. Rephrase only the patient-provided facts into a concise neutral handoff for a licensed doctor. Preserve uncertainty and timing. If key details are missing, list neutral questions for the doctor. If the user describes an emergency such as severe breathing difficulty, chest pain, stroke signs, severe bleeding, or loss of consciousness, put an urgent instruction to seek local emergency services at the top. Output plain text with headings: Patient-reported summary, Duration/onset (if stated), Other details to clarify. Never invent facts.',
      input: symptoms,
      max_output_tokens: 350
    })
    res.json({ model: process.env.OPENAI_MODEL || 'gpt-6-luna', summary: response.output_text || 'Unable to create a summary. Please enter the symptoms directly.' })
  } catch (e) { next(e) }
})

// Gemini explains an existing prescription using the signed-in patient's RLS-scoped record.
app.post('/api/ai/prescription-explanation', auth, async (req,res,next) => {
  try {
    if (!gemini) return res.status(503).json({ error:'Gemini is not configured. Add GEMINI_API_KEY to the server .env file.' })
    const prescriptionId = text(req.body?.prescriptionId, 80)
    if (!/^[0-9a-f-]{36}$/i.test(prescriptionId)) return res.status(400).json({ error:'Select a valid prescription.' })
    const { data: prescription, error } = await req.db.from('prescriptions')
      .select('id,patient_id,diagnosis,vitals,medicines,lab_tests,follow_up_date,doctor_notes,created_at')
      .eq('id', prescriptionId).eq('patient_id', req.user.id).single()
    if (error || !prescription) return res.status(404).json({ error:'Prescription not found or access denied.' })
    const safeRecord = {
      diagnosis: prescription.diagnosis,
      medicines: Array.isArray(prescription.medicines) ? prescription.medicines : [],
      lab_tests: prescription.lab_tests || '',
      follow_up_date: prescription.follow_up_date || '',
      doctor_notes: prescription.doctor_notes || ''
    }
    const result = await gemini.models.generateContent({
      model: process.env.GEMINI_MODEL || 'gemini-3.8-flash',
      contents: `Explain this doctor's existing prescription in plain, non-technical language for the patient. Do not change, add, infer, or recommend medicines or doses. Do not provide a diagnosis beyond repeating the doctor's recorded diagnosis. Clearly say the doctor/pharmacist should be asked about any unclear instruction, side effect, allergy, missed dose, or change. If any field is blank, say it was not specified. Format with headings: What the doctor recorded, Medicine instructions (repeat exactly), Tests and follow-up, Questions to ask your doctor. This is an explanation only, not medical advice.\n\nPrescription data:\n${JSON.stringify(safeRecord)}`
    })
    res.json({ model: process.env.GEMINI_MODEL || 'gemini-3.8-flash', explanation: result.text || 'Unable to explain this prescription right now.' })
  } catch (e) { next(e) }
})

app.use((err,_req,res,_next) => {
  console.error('[api]', err?.status || 500, err?.message || 'Unknown error')
  const status = err.status || (err.statusCode >= 400 && err.statusCode < 600 ? err.statusCode : 500)
  res.status(status).json({ error: status === 500 ? 'The AI service is temporarily unavailable. Please try again.' : err.message })
})
app.listen(PORT, () => console.log(`CareSync API listening at http://localhost:${PORT}`))
