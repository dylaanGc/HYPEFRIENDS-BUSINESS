-- Deactivate the matching store listing when a finance inventory product is deleted.
-- Keep the catalog row so historical web-order items retain their foreign key.
-- Also remove only the four listings identified by the user from the current store catalog.
create or replace function public.sync_product_catalog_trigger()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if tg_op='DELETE' then
    if old.store_product_id is not null and old.store_product_id<>'' then
      update public.web_store_catalog
      set active=false,product_id=null,updated_at=now()
      where store_product_id=old.store_product_id;
    end if;
    return old;
  end if;
  perform public.sync_web_catalog_from_product(new.id);
  return new;
end; $$;

update public.web_store_catalog
set active=false,updated_at=now()
where lower(btrim(product_name)) in (
  lower('Hoodie - Chrome Hearts Negro'),
  lower('Hoodie - Chrome Hearts x Drake Blanco'),
  lower('Hoodie - Chrome Hearts Negro Colores'),
  lower('T-Shirt - Chrome Hearts Negra Colores')
);
