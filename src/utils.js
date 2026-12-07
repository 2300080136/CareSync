export const SPECIALIZATIONS = ['Cardiology','Dermatology','General Physician','Pediatrics','Orthopedics','Neurology','Gynecology','ENT','Ophthalmology','Psychiatry','Dentistry']
export const DAYS = ['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday']
export const todayISO = () => new Date().toLocaleDateString('en-CA')
export const formatDate = d => d ? new Date(`${d}T00:00:00`).toLocaleDateString('en-IN',{day:'numeric',month:'short',year:'numeric'}) : '—'
export const formatTime = t => String(t || '').slice(0,5)
export function makeSlots(start, end, duration) {
  if (!start || !end || !duration) return []
  const [sh,sm] = start.slice(0,5).split(':').map(Number), [eh,em] = end.slice(0,5).split(':').map(Number)
  let cursor = sh*60+sm, finish = eh*60+em, slots=[]
  while (cursor + Number(duration) <= finish) {
    const h=Math.floor(cursor/60), m=cursor%60
    const suffix=h>=12?'PM':'AM', hh=(h%12)||12
    slots.push(`${String(hh).padStart(2,'0')}:${String(m).padStart(2,'0')} ${suffix}`)
    cursor += Number(duration)
  }
  return slots
}
export const initials = name => (name || 'U').split(' ').map(x=>x[0]).slice(0,2).join('').toUpperCase()
export const statusLabel = s => ({booked:'Booked',in_progress:'In Consultation',completed:'Completed',cancelled:'Cancelled'}[s] || s)
