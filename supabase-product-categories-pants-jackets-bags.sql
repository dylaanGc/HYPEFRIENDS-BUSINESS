-- Add the Pants, Jackets, and Bags categories to existing installations.
insert into public.product_categories(name,slug,sort_order) values
  ('Pants','pants',25),
  ('Jackets','jackets',35),
  ('Bags','bags',45)
on conflict (slug) do nothing;
