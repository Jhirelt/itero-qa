-- New Yes/No question on each ticket: was there a previous replacement before this escalation?
alter table public.escalation_ticket_details add column if not exists previous_replacement text check (previous_replacement in ('Yes','No'));
