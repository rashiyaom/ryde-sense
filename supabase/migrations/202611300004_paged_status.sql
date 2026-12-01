-- Bounded keyset status reads; retain old RPC for existing clients.
create function public.community_report_statuses_page(after_key text, page_size integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if page_size is null or page_size < 1 or page_size > 200 then raise exception 'Page size must be 1..200'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
    'reportKey', x."reportKey", 'resultStatus', x."resultStatus", 'sharedEventId', x."sharedEventId",
    'verificationStatus', case when r.withdrawn then 'withdrawn'
       when h.status = 'disputed' then 'disputed'
       when public.hazard_is_public(h.id) then 'verified' when h.id is not null then 'candidate' else x."verificationStatus" end,
    'reasonCode', x."reasonCode") order by x."reportKey")
    from (select * from public.crowd_report_results
      where "ownerUid" = auth.uid() and (after_key is null or "reportKey" > after_key)
      order by "reportKey" limit page_size) x join public.crowd_reports r using ("reportKey")
    left join public.shared_road_events h on h.id = x."sharedEventId"
    where x."ownerUid" = auth.uid()), '[]'::jsonb);
end; $$;
revoke all on function public.community_report_statuses_page(text,integer) from public, anon;
grant execute on function public.community_report_statuses_page(text,integer) to authenticated;
