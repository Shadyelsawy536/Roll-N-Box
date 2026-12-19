-- Safe in-place editing for posted invoices; preserves existing payments and audit history.
create or replace function public.update_sales_invoice(
  p_invoice_id uuid, p_warehouse_id uuid, p_customer_id uuid,
  p_invoice_date timestamptz, p_due_date date, p_notes text,
  p_items jsonb, p_shipping_amount numeric
) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare
  v_owner uuid := private.current_workspace_owner_id(); v_invoice public.sales_invoices%rowtype;
  v_item jsonb; v_product_id uuid; v_qty numeric(14,3); v_price numeric(14,2);
  v_cost numeric(14,2); v_discount numeric(14,2); v_tax numeric(14,2);
  v_line numeric(14,2); v_subtotal numeric(14,2):=0; v_discounts numeric(14,2):=0;
  v_taxes numeric(14,2):=0; v_shipping numeric(14,2):=coalesce(p_shipping_amount,0);
  v_total numeric(14,2); v_available numeric(14,3); v_requested numeric(14,3); v_tracks_stock boolean; v_paid numeric(14,2); v_recorded_paid numeric(14,2);
begin
  if v_owner is null then raise exception 'Authentication required'; end if;
  select * into v_invoice from public.sales_invoices where id=p_invoice_id and owner_id=v_owner for update;
  if not found or v_invoice.status <> 'posted' then raise exception 'Posted sales invoice not found'; end if;
  if exists(select 1 from public.sales_returns where owner_id=v_owner and sales_invoice_id=p_invoice_id)
    or exists(select 1 from public.installments where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id) then
    raise exception 'Cannot edit an invoice linked to returns or installments';
  end if;
  select coalesce(sum(amount),0) into v_recorded_paid
  from public.cash_transactions
  where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id;
  if round(v_recorded_paid,2) <> round(coalesce(v_invoice.paid_total,0),2) then
    raise exception 'Invoice payment ledger does not match its recorded paid total; review payments before editing';
  end if;
  if v_shipping < 0 then raise exception 'Shipping amount cannot be negative'; end if;
  if not exists(select 1 from public.warehouses where id=p_warehouse_id and owner_id=v_owner and is_active) then raise exception 'Invalid warehouse'; end if;
  if p_customer_id is not null and not exists(select 1 from public.customers where id=p_customer_id and owner_id=v_owner and is_active) then raise exception 'Invalid customer'; end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Invoice requires items'; end if;

  -- Reverse the net stock effect of every previous version, preserving an auditable movement trail.
  insert into public.stock_movements(owner_id,product_id,warehouse_id,movement_type,quantity_delta,unit_cost,reference_type,reference_id,notes)
  select owner_id,product_id,warehouse_id,'adjustment',-quantity_delta,unit_cost,'sales_invoice',p_invoice_id,'Edit reversal for sales invoice #'||v_invoice.invoice_number
  from public.stock_movements where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id;

  for v_item in select value from jsonb_array_elements(p_items) loop
    begin
      v_product_id := (v_item->>'product_id')::uuid; v_qty := (v_item->>'quantity')::numeric;
      v_price := (v_item->>'unit_price')::numeric;
      v_discount := coalesce((v_item->>'discount_amount')::numeric,0);
      v_tax := coalesce((v_item->>'tax_amount')::numeric,0);
    exception when others then raise exception 'Invalid item data'; end;
    if v_qty<=0 or v_price<0 or v_discount<0 or v_tax<0 then raise exception 'Invalid quantity or amount'; end if;
    select cost_price,track_stock into v_cost,v_tracks_stock from public.products where id=v_product_id and owner_id=v_owner and is_active;
    if not found then raise exception 'Invalid product'; end if;
    v_line := round(v_qty*v_price,2)-v_discount+v_tax;
    if v_line<0 then raise exception 'Discount exceeds line value'; end if;
    v_subtotal:=v_subtotal+round(v_qty*v_price,2); v_discounts:=v_discounts+v_discount; v_taxes:=v_taxes+v_tax;
    if v_tracks_stock then
      perform pg_advisory_xact_lock(hashtextextended(v_owner::text||':'||p_warehouse_id::text||':'||v_product_id::text,0));
      select coalesce(sum(quantity_delta),0) into v_available from public.stock_movements where owner_id=v_owner and product_id=v_product_id and warehouse_id=p_warehouse_id;
      select coalesce(sum((x->>'quantity')::numeric),0) into v_requested from jsonb_array_elements(p_items) x where x->>'product_id'=v_product_id::text;
      if v_available < v_requested then raise exception 'Insufficient stock for product %. Available: %, requested: %',v_product_id,v_available,v_requested; end if;
    end if;
  end loop;
  v_total:=v_subtotal-v_discounts+v_taxes+v_shipping;
  v_paid:=coalesce(v_invoice.paid_total,0);
  if v_total<0 then raise exception 'Invalid invoice total'; end if;
  if v_paid>v_total then raise exception 'The new total cannot be lower than the amount already collected'; end if;

  delete from public.sales_invoice_items where owner_id=v_owner and invoice_id=p_invoice_id;
  update public.sales_invoices set customer_id=p_customer_id,warehouse_id=p_warehouse_id,
    invoice_date=coalesce(p_invoice_date,invoice_date),due_date=p_due_date,notes=nullif(trim(p_notes),''),
    subtotal=v_subtotal,discount_total=v_discounts,tax_total=v_taxes,shipping_amount=v_shipping,
    total=v_total,paid_total=v_paid,
    payment_status=case when v_paid=0 then 'unpaid' when v_paid>=v_total then 'paid' else 'partial' end
  where id=p_invoice_id and owner_id=v_owner;

  update public.cash_transactions
  set customer_id=p_customer_id
  where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id;

  for v_item in select value from jsonb_array_elements(p_items) loop
    v_product_id:=(v_item->>'product_id')::uuid; v_qty:=(v_item->>'quantity')::numeric;
    v_price:=(v_item->>'unit_price')::numeric; v_discount:=coalesce((v_item->>'discount_amount')::numeric,0);
    v_tax:=coalesce((v_item->>'tax_amount')::numeric,0);
    select cost_price,track_stock into v_cost,v_tracks_stock from public.products where id=v_product_id and owner_id=v_owner;
    v_line:=round(v_qty*v_price,2)-v_discount+v_tax;
    insert into public.sales_invoice_items(owner_id,invoice_id,product_id,description,quantity,unit_price,unit_cost,discount_amount,tax_amount,line_total)
    select v_owner,p_invoice_id,v_product_id,name,v_qty,v_price,v_cost,v_discount,v_tax,v_line from public.products where id=v_product_id and owner_id=v_owner;
    if v_tracks_stock then
      insert into public.stock_movements(owner_id,product_id,warehouse_id,movement_type,quantity_delta,unit_cost,reference_type,reference_id,notes)
      values(v_owner,v_product_id,p_warehouse_id,'sale',-v_qty,v_cost,'sales_invoice',p_invoice_id,'Updated sales invoice #'||v_invoice.invoice_number);
    end if;
  end loop;
  insert into public.audit_logs(owner_id,actor_id,action,entity_type,entity_id,summary,metadata)
  values(v_owner,auth.uid(),'update','sales_invoice',p_invoice_id::text,'Updated sales invoice #'||v_invoice.invoice_number,jsonb_build_object('total',v_total,'shipping_amount',v_shipping));
  return jsonb_build_object('invoice_id',p_invoice_id,'invoice_number',v_invoice.invoice_number,'total',v_total,'shipping_amount',v_shipping);
end;
$$;

create or replace function public.update_purchase_invoice(
  p_invoice_id uuid, p_warehouse_id uuid, p_supplier_id uuid,
  p_supplier_invoice_number text, p_invoice_date timestamptz, p_due_date date,
  p_notes text, p_items jsonb
) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare
  v_owner uuid := private.current_workspace_owner_id(); v_invoice public.purchase_invoices%rowtype;
  v_item jsonb; v_product_id uuid; v_qty numeric(14,3); v_cost numeric(14,2);
  v_discount numeric(14,2); v_tax numeric(14,2); v_line numeric(14,2);
  v_subtotal numeric(14,2):=0; v_discounts numeric(14,2):=0; v_taxes numeric(14,2):=0;
  v_total numeric(14,2); v_available numeric(14,3); v_requested numeric(14,3); v_paid numeric(14,2); v_recorded_paid numeric(14,2);
begin
  if v_owner is null then raise exception 'Authentication required'; end if;
  select * into v_invoice from public.purchase_invoices where id=p_invoice_id and owner_id=v_owner for update;
  if not found or v_invoice.status <> 'posted' then raise exception 'Posted purchase invoice not found'; end if;
  if exists(select 1 from public.purchase_returns where owner_id=v_owner and purchase_invoice_id=p_invoice_id)
    or exists(select 1 from public.installments where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id) then
    raise exception 'Cannot edit an invoice linked to returns or installments';
  end if;
  select coalesce(sum(amount),0) into v_recorded_paid
  from public.cash_transactions
  where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id;
  if round(v_recorded_paid,2) <> round(coalesce(v_invoice.paid_total,0),2) then
    raise exception 'Invoice payment ledger does not match its recorded paid total; review payments before editing';
  end if;
  if not exists(select 1 from public.warehouses where id=p_warehouse_id and owner_id=v_owner and is_active) then raise exception 'Invalid warehouse'; end if;
  if p_supplier_id is not null and not exists(select 1 from public.suppliers where id=p_supplier_id and owner_id=v_owner and is_active) then raise exception 'Invalid supplier'; end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Invoice requires items'; end if;

  if exists (
    select 1
    from (
      select product_id,warehouse_id,sum(quantity_delta) as invoice_quantity
      from public.stock_movements
      where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id
      group by product_id,warehouse_id
    ) original
    where (
      select coalesce(sum(sm.quantity_delta),0)
      from public.stock_movements sm
      where sm.owner_id=v_owner and sm.product_id=original.product_id and sm.warehouse_id=original.warehouse_id
    ) - original.invoice_quantity < 0
  ) then
    raise exception 'Cannot edit this invoice because some purchased stock has already been consumed';
  end if;

  insert into public.stock_movements(owner_id,product_id,warehouse_id,movement_type,quantity_delta,unit_cost,reference_type,reference_id,notes)
  select owner_id,product_id,warehouse_id,'adjustment',-quantity_delta,unit_cost,'purchase_invoice',p_invoice_id,'Edit reversal for purchase invoice #'||v_invoice.invoice_number
  from public.stock_movements where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id;

  for v_item in select value from jsonb_array_elements(p_items) loop
    begin
      v_product_id:=(v_item->>'product_id')::uuid; v_qty:=(v_item->>'quantity')::numeric;
      v_cost:=(v_item->>'unit_cost')::numeric; v_discount:=coalesce((v_item->>'discount_amount')::numeric,0);
      v_tax:=coalesce((v_item->>'tax_amount')::numeric,0);
    exception when others then raise exception 'Invalid item data'; end;
    if v_qty<=0 or v_cost<0 or v_discount<0 or v_tax<0 then raise exception 'Invalid quantity or amount'; end if;
    if not exists(select 1 from public.products where id=v_product_id and owner_id=v_owner and is_active) then raise exception 'Invalid product'; end if;
    v_line:=round(v_qty*v_cost,2)-v_discount+v_tax;
    if v_line<0 then raise exception 'Discount exceeds line value'; end if;
    v_subtotal:=v_subtotal+round(v_qty*v_cost,2); v_discounts:=v_discounts+v_discount; v_taxes:=v_taxes+v_tax;
  end loop;
  v_total:=v_subtotal-v_discounts+v_taxes;
  v_paid:=coalesce(v_invoice.paid_total,0);
  if v_total<0 then raise exception 'Invalid invoice total'; end if;
  if v_paid>v_total then raise exception 'The new total cannot be lower than the amount already paid'; end if;
  -- After reversing this invoice, stock must still remain nonnegative.
  for v_item in select value from jsonb_array_elements(p_items) loop
    v_product_id:=(v_item->>'product_id')::uuid;
    perform pg_advisory_xact_lock(hashtextextended(v_owner::text||':'||p_warehouse_id::text||':'||v_product_id::text,0));
    select coalesce(sum(quantity_delta),0) into v_available from public.stock_movements where owner_id=v_owner and product_id=v_product_id and warehouse_id=p_warehouse_id;
    select coalesce(sum((x->>'quantity')::numeric),0) into v_requested from jsonb_array_elements(p_items) x where x->>'product_id'=v_product_id::text;
    if v_available < 0 then raise exception 'Cannot edit this invoice because stock was already consumed for product %',v_product_id; end if;
  end loop;

  delete from public.purchase_invoice_items where owner_id=v_owner and invoice_id=p_invoice_id;
  update public.purchase_invoices set supplier_id=p_supplier_id,warehouse_id=p_warehouse_id,
    supplier_invoice_number=nullif(trim(p_supplier_invoice_number),''),invoice_date=coalesce(p_invoice_date,invoice_date),
    due_date=p_due_date,notes=nullif(trim(p_notes),''),subtotal=v_subtotal,discount_total=v_discounts,
    tax_total=v_taxes,total=v_total,paid_total=v_paid,
    payment_status=case when v_paid=0 then 'unpaid' when v_paid>=v_total then 'paid' else 'partial' end
  where id=p_invoice_id and owner_id=v_owner;

  update public.cash_transactions
  set supplier_id=p_supplier_id
  where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id;

  for v_item in select value from jsonb_array_elements(p_items) loop
    v_product_id:=(v_item->>'product_id')::uuid; v_qty:=(v_item->>'quantity')::numeric;
    v_cost:=(v_item->>'unit_cost')::numeric; v_discount:=coalesce((v_item->>'discount_amount')::numeric,0);
    v_tax:=coalesce((v_item->>'tax_amount')::numeric,0); v_line:=round(v_qty*v_cost,2)-v_discount+v_tax;
    insert into public.purchase_invoice_items(owner_id,invoice_id,product_id,quantity,unit_cost,discount_amount,tax_amount,line_total)
    values(v_owner,p_invoice_id,v_product_id,v_qty,v_cost,v_discount,v_tax,v_line);
    insert into public.stock_movements(owner_id,product_id,warehouse_id,movement_type,quantity_delta,unit_cost,reference_type,reference_id,notes)
    values(v_owner,v_product_id,p_warehouse_id,'purchase',v_qty,v_cost,'purchase_invoice',p_invoice_id,'Updated purchase invoice #'||v_invoice.invoice_number);
  end loop;
  insert into public.audit_logs(owner_id,actor_id,action,entity_type,entity_id,summary,metadata)
  values(v_owner,auth.uid(),'update','purchase_invoice',p_invoice_id::text,'Updated purchase invoice #'||v_invoice.invoice_number,jsonb_build_object('total',v_total));
  return jsonb_build_object('invoice_id',p_invoice_id,'invoice_number',v_invoice.invoice_number,'total',v_total);
end;
$$;

revoke all on function public.update_sales_invoice(uuid,uuid,uuid,timestamptz,date,text,jsonb,numeric) from public,anon;
grant execute on function public.update_sales_invoice(uuid,uuid,uuid,timestamptz,date,text,jsonb,numeric) to authenticated;
revoke all on function public.update_purchase_invoice(uuid,uuid,uuid,text,timestamptz,date,text,jsonb) from public,anon;
grant execute on function public.update_purchase_invoice(uuid,uuid,uuid,text,timestamptz,date,text,jsonb) to authenticated;

-- Disable the former unpaid-only RPCs so stale clients cannot bypass the new rules.
revoke all on function public.update_unpaid_sales_invoice(uuid,uuid,uuid,timestamptz,date,text,jsonb,numeric) from public,anon,authenticated;
revoke all on function public.update_unpaid_purchase_invoice(uuid,uuid,uuid,text,timestamptz,date,text,jsonb) from public,anon,authenticated;
