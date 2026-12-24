-- ============================================================
-- Supabase setup for the Personal Knowledge Base Assistant
-- Run this in the Supabase dashboard -> SQL Editor.
--
-- Safe to run on a new project, on a project that ran an earlier
-- version of this script, and more than once. It never deletes notes.
--
-- Access: n8n must connect with the SERVICE-ROLE (secret) key. The anon
-- (publishable) key and signed-in users get no access to the notes.
--
-- Embeddings: Cohere embed-multilingual-v3.0  ->  1024 dimensions.
-- If you switch to a different embedding model, change vector(1024)
-- in BOTH the table and the function to match the new dimension.
-- ============================================================

-- All or nothing: the table is never visible without its access rules.
begin;

-- 1. Enable the pgvector extension
create extension if not exists vector;

-- 2. Table that stores note chunks + their embeddings
create table if not exists public.documents (
  id        bigserial primary key,
  content   text,
  metadata  jsonb,
  embedding vector(1024)
);

-- 3. Row-level security: only the service role may touch the notes.
--    The service role bypasses row-level security in Supabase; the policy
--    states the intended access explicitly. No other role has a policy.
alter table public.documents enable row level security;

drop policy if exists "service role manages documents" on public.documents;
create policy "service role manages documents"
  on public.documents
  for all
  to service_role
  using (true)
  with check (true);

-- 4. Table privileges. Supabase can grant these to the API roles by default,
--    so remove them and grant back only what the workflow needs.
revoke all on table public.documents from public, anon, authenticated;
revoke all on sequence public.documents_id_seq from public, anon, authenticated;
grant select, insert, update, delete on table public.documents to service_role;
grant usage, select on sequence public.documents_id_seq to service_role;

-- 5. Similarity-search function used by the n8n Supabase Vector Store node.
--    Column references are qualified with the table name (documents.*) to
--    avoid the "column reference is ambiguous" (42702) error that occurs
--    when an output column name collides with a table column name.
--
--    Each note comes back inside <note-CODE id="..."> ... </note-CODE>, so the
--    assistant can tell stored text from its own rules. CODE is random for
--    every call, so stored text cannot contain the matching closing tag. Plain
--    note tags inside the text are escaped as well. Stored rows are not changed.
--
--    At most 50 rows are returned per call.
create or replace function public.match_documents (
  query_embedding vector(1024),
  match_count int default 10,
  filter jsonb default '{}'
) returns table (
  id         bigint,
  content    text,
  metadata   jsonb,
  similarity float
) language plpgsql
volatile
security invoker
set search_path = public, extensions, pg_temp
as $$
declare
  note_tag text := 'note-' || left(replace(gen_random_uuid()::text, '-', ''), 12);
begin
  return query
  select
    documents.id,
    '<' || note_tag || ' id="' || documents.id || '">' || chr(10)
      || regexp_replace(coalesce(documents.content, ''), '<(?=\s*/?\s*note)', '&lt;', 'gi')
      || chr(10) || '</' || note_tag || '>',
    documents.metadata,
    1 - (documents.embedding <=> query_embedding) as similarity
  from public.documents
  where documents.metadata @> coalesce(filter, '{}'::jsonb)
  order by documents.embedding <=> query_embedding
  limit least(greatest(coalesce(match_count, 10), 0), 50);
end;
$$;

-- 6. Functions are executable by everyone by default. Restrict this one.
revoke execute on function public.match_documents(vector, int, jsonb)
  from public, anon, authenticated;
grant execute on function public.match_documents(vector, int, jsonb)
  to service_role;

commit;
