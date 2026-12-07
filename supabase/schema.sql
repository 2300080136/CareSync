-- CareSync database schema. Run once in Supabase SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  email text not null,
  role text not null default 'patient' check (role in ('patient','doctor','admin')),
  phone text,
  age integer check (age is null or age between 0 and 125),
  gender text,
  created_at timestamptz not null default now()
);

create table if not exists public.doctors (
  id uuid primary key references public.profiles(id) on delete cascade,
  specialization text not null default 'General Physician',
  qualification text not null default '',
  experience_years integer not null default 0 check (experience_years >= 0),
  consultation_fee numeric(10,2) not null default 0 check (consultation_fee >= 0),
  clinic_address text not null default '',
  available_days text[] not null default array['Monday','Tuesday','Wednesday','Thursday','Friday']::text[],
  slot_duration_mins integer not null default 20 check (slot_duration_mins between 5 and 240),
  start_time time not null default '09:00',
  end_time time not null default '17:00',
  is_verified boolean not null default false,
  updated_at timestamptz not null default now(),
  check (end_time > start_time)
);

create table if not exists public.appointments (
  id uuid primary key default gen_random_uuid(),
  patient_id uuid not null references public.profiles(id) on delete restrict,
  doctor_id uuid not null references public.doctors(id) on delete restrict,
  appointment_date date not null,
  time_slot text not null,
  token_number integer not null check (token_number > 0),
  symptoms text not null default '',
  status text not null default 'booked' check (status in ('booked','in_progress','completed','cancelled')),
  created_at timestamptz not null default now()
);
create unique index if not exists appointments_active_slot_unique
  on public.appointments(doctor_id, appointment_date, time_slot)
  where status <> 'cancelled';
create index if not exists appointments_patient_date_idx on public.appointments(patient_id, appointment_date desc);
create index if not exists appointments_doctor_date_token_idx on public.appointments(doctor_id, appointment_date, token_number);

create table if not exists public.prescriptions (
  id uuid primary key default gen_random_uuid(),
  appointment_id uuid not null unique references public.appointments(id) on delete restrict,
  patient_id uuid not null references public.profiles(id) on delete restrict,
  doctor_id uuid not null references public.doctors(id) on delete restrict,
  diagnosis text not null,
  vitals jsonb not null default '{}'::jsonb,
  medicines jsonb not null default '[]'::jsonb check (jsonb_typeof(medicines) = 'array'),
  lab_tests text,
  follow_up_date date,
  doctor_notes text,
  created_at timestamptz not null default now()
);
create index if not exists prescriptions_patient_created_idx on public.prescriptions(patient_id, created_at desc);

-- SECURITY DEFINER helper avoids recursive RLS checks when policies need the caller's role.
create or replace function public.current_role()
returns text language sql stable security definer set search_path = public
as $$ select role from public.profiles where id = auth.uid() $$;
grant execute on function public.current_role() to authenticated;

-- Signup trigger: role is restricted to patient/doctor; admin is provisioned by an existing trusted admin.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public
as $$
declare requested_role text;
begin
  requested_role := coalesce(new.raw_user_meta_data->>'role', 'patient');
  if requested_role not in ('patient','doctor') then requested_role := 'patient'; end if;
  insert into public.profiles(id, full_name, email, role, phone)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name',''), new.email,
          requested_role, nullif(new.raw_user_meta_data->>'phone',''))
  on conflict (id) do nothing;
  return new;
end;
$$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Atomic booking and token allocation. A per-doctor/day advisory lock serializes token assignment.
create or replace function public.book_appointment(
  p_doctor_id uuid, p_appointment_date date, p_time_slot text, p_symptoms text default ''
) returns public.appointments
language plpgsql security definer set search_path = public
as $$
declare next_token integer; result public.appointments; caller_role text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select role into caller_role from public.profiles where id = auth.uid();
  if caller_role <> 'patient' then raise exception 'Only patients can book appointments'; end if;
  if p_appointment_date < current_date then raise exception 'Cannot book a past date'; end if;
  if not exists (select 1 from public.doctors d where d.id = p_doctor_id and d.is_verified) then
    raise exception 'Doctor is not available for booking';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_doctor_id::text || ':' || p_appointment_date::text, 0));
  select coalesce(max(token_number),0)+1 into next_token
    from public.appointments
    where doctor_id = p_doctor_id and appointment_date = p_appointment_date;
  insert into public.appointments(patient_id, doctor_id, appointment_date, time_slot, token_number, symptoms)
  values(auth.uid(), p_doctor_id, p_appointment_date, p_time_slot, next_token, coalesce(p_symptoms,''))
  returning * into result;
  return result;
end;
$$;
revoke all on function public.book_appointment(uuid,date,text,text) from public;
grant execute on function public.book_appointment(uuid,date,text,text) to authenticated;

-- Enforce appointment transitions/ownership and prevent clients forging doctor/patient IDs.
create or replace function public.guard_appointment_update()
returns trigger language plpgsql security definer set search_path = public
as $$
declare caller_role text;
begin
  select role into caller_role from public.profiles where id = auth.uid();
  if caller_role = 'admin' then return new; end if;
  if caller_role = 'doctor' and old.doctor_id = auth.uid() then
    if new.patient_id <> old.patient_id or new.doctor_id <> old.doctor_id or
       new.appointment_date <> old.appointment_date or new.time_slot <> old.time_slot or
       new.token_number <> old.token_number then raise exception 'Appointment identity fields are immutable'; end if;
    return new;
  end if;
  if caller_role = 'patient' and old.patient_id = auth.uid() then
    if new.status <> 'cancelled' or old.status <> 'booked' or
       new.patient_id <> old.patient_id or new.doctor_id <> old.doctor_id or
       new.appointment_date <> old.appointment_date or new.time_slot <> old.time_slot or
       new.token_number <> old.token_number or new.symptoms <> old.symptoms then
      raise exception 'Patients may only cancel booked appointments';
    end if;
    return new;
  end if;
  raise exception 'Not authorized';
end;
$$;
drop trigger if exists appointments_update_guard on public.appointments;
create trigger appointments_update_guard before update on public.appointments
for each row execute function public.guard_appointment_update();

alter table public.profiles enable row level security;
alter table public.doctors enable row level security;
alter table public.appointments enable row level security;
alter table public.prescriptions enable row level security;

-- Profiles: users see/update their own record; doctors can see their booked patients; admins see all.
drop policy if exists "profiles_select_related" on public.profiles;
create policy "profiles_select_related" on public.profiles for select to authenticated
using (
  id = auth.uid()
  or exists(select 1 from public.appointments a where a.patient_id = profiles.id and a.doctor_id = auth.uid())
  or exists(select 1 from public.doctors d where d.id = profiles.id and d.is_verified = true)
  or public.current_role() = 'admin'
);
drop policy if exists "profiles_update_self_or_admin" on public.profiles;
create policy "profiles_update_self_or_admin" on public.profiles for update to authenticated
using (id = auth.uid() or public.current_role() = 'admin')
with check (
  (id = auth.uid() and role = public.current_role())
  or public.current_role() = 'admin'
);

-- Doctor directory is public to authenticated users, but only verified profiles are exposed.
drop policy if exists "doctors_read_verified_or_self_admin" on public.doctors;
create policy "doctors_read_verified_or_self_admin" on public.doctors for select to authenticated
using (is_verified = true or id = auth.uid() or public.current_role() = 'admin');
drop policy if exists "doctors_insert_self" on public.doctors;
create policy "doctors_insert_self" on public.doctors for insert to authenticated
with check (id = auth.uid() and public.current_role() = 'doctor');
drop policy if exists "doctors_update_self_admin" on public.doctors;
create policy "doctors_update_self_admin" on public.doctors for update to authenticated
using (id = auth.uid() or public.current_role() = 'admin')
with check (
  (id = auth.uid() and is_verified = (select d.is_verified from public.doctors d where d.id=auth.uid()))
  or public.current_role() = 'admin'
);

-- Appointments visibility and writes.
drop policy if exists "appointments_select_related" on public.appointments;
create policy "appointments_select_related" on public.appointments for select to authenticated
using (
  patient_id = auth.uid() or doctor_id = auth.uid()
  or public.current_role() = 'admin'
);
drop policy if exists "appointments_insert_patient" on public.appointments;
create policy "appointments_insert_patient" on public.appointments for insert to authenticated
with check (patient_id = auth.uid() and public.current_role() = 'patient');
drop policy if exists "appointments_update_related" on public.appointments;
create policy "appointments_update_related" on public.appointments for update to authenticated
using (
  patient_id = auth.uid() or doctor_id = auth.uid()
  or public.current_role() = 'admin'
)
with check (
  patient_id = auth.uid() or doctor_id = auth.uid()
  or public.current_role() = 'admin'
);

-- Prescriptions: patient, issuing doctor and admin only.
drop policy if exists "prescriptions_select_related" on public.prescriptions;
create policy "prescriptions_select_related" on public.prescriptions for select to authenticated
using (
  patient_id = auth.uid() or doctor_id = auth.uid()
  or public.current_role() = 'admin'
);
drop policy if exists "prescriptions_insert_doctor" on public.prescriptions;
create policy "prescriptions_insert_doctor" on public.prescriptions for insert to authenticated
with check (
  doctor_id = auth.uid()
  and public.current_role() = 'doctor'
  and exists(select 1 from public.appointments a where a.id=appointment_id and a.doctor_id=auth.uid() and a.patient_id=prescriptions.patient_id and a.status in ('booked','in_progress'))
);
drop policy if exists "prescriptions_update_doctor_admin" on public.prescriptions;
create policy "prescriptions_update_doctor_admin" on public.prescriptions for update to authenticated
using (doctor_id = auth.uid() or public.current_role() = 'admin')
with check (doctor_id = auth.uid() or public.current_role() = 'admin');

-- Add tables to Realtime publication without failing if already present.
do $$
begin
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='appointments') then
    alter publication supabase_realtime add table public.appointments;
  end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='prescriptions') then
    alter publication supabase_realtime add table public.prescriptions;
  end if;
end $$;
