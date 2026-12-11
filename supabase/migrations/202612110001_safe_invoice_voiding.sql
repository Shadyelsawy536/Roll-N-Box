-- Safe invoice voiding for posted sales and purchase invoices.
-- This preserves invoice history and refuses to void invoices with downstream
-- returns, installment schedules, or additional receipts/payments.
create or replace function public.void_sales_invoice(p_invoice_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_owner uuid := private.current_workspace_owner_id();
  v_invoice public.sales_invoices%rowtype;
  v_tx_count integer;
  v_stock_count integer;
begin
  if v_owner is null then raise exception 'Authentication required'; end if;
  select * into v_invoice
  from public.sales_invoices
  where id=p_invoice_id and owner_id=v_owner
  for update;
  if not found then raise exception 'Sales invoice not found'; end if;
  if v_invoice.status <> 'posted' then raise exception 'Only posted invoices can be voided'; end if;

  if exists(select 1 from public.sales_returns where owner_id=v_owner and sales_invoice_id=p_invoice_id) then
    raise exception 'Cannot void this invoice because it has sales returns';
  end if;
  if exists(select 1 from public.installments where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id) then
    raise exception 'Cannot void this invoice because it has an installment schedule';
  end if;

  select count(*) into v_tx_count from public.cash_transactions
  where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id;
  if v_tx_count > 1 then
    raise exception 'Cannot void this invoice because it has additional receipts or payments';
  end if;
  if v_invoice.paid_total > 0 and v_tx_count <> 1 then
    raise exception 'Cannot safely reverse the invoice receipt; contact support';
  end if;

  select count(*) into v_stock_count from public.stock_movements
  where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id;
  if v_stock_count > 0 then
    insert into public.stock_movements(owner_id,product_id,warehouse_id,movement_type,quantity_delta,unit_cost,reference_type,reference_id,notes)
    select owner_id,product_id,warehouse_id,'adjustment',-quantity_delta,unit_cost,
           'sales_invoice_void',p_invoice_id,'Reversal of sales invoice #'||v_invoice.invoice_number::text
    from public.stock_movements
    where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id;
  end if;

  delete from public.cash_transactions
  where owner_id=v_owner and reference_type='sales_invoice' and reference_id=p_invoice_id;

  update public.sales_invoices
  set status='void', paid_total=0, payment_status='unpaid',
      notes=concat_ws(E'\n',nullif(notes,''),'تم إلغاء الفاتورة وعكس أثرها المحاسبي')
  where id=p_invoice_id and owner_id=v_owner;

  insert into public.audit_logs(owner_id,actor_id,action,entity_type,entity_id,summary,metadata)
  values(v_owner,auth.uid(),'void','sales_invoice',p_invoice_id::text,
         'Voided sales invoice #'||v_invoice.invoice_number::text,
         jsonb_build_object('invoice_number',v_invoice.invoice_number,'total',v_invoice.total));

  return jsonb_build_object('invoice_id',p_invoice_id,'invoice_number',v_invoice.invoice_number,'status','void');
end;
$$;

create or replace function public.void_purchase_invoice(p_invoice_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_owner uuid := private.current_workspace_owner_id();
  v_invoice public.purchase_invoices%rowtype;
  v_tx_count integer;
  v_stock_count integer;
begin
  if v_owner is null then raise exception 'Authentication required'; end if;
  select * into v_invoice
  from public.purchase_invoices
  where id=p_invoice_id and owner_id=v_owner
  for update;
  if not found then raise exception 'Purchase invoice not found'; end if;
  if v_invoice.status <> 'posted' then raise exception 'Only posted invoices can be voided'; end if;

  if exists(select 1 from public.purchase_returns where owner_id=v_owner and purchase_invoice_id=p_invoice_id) then
    raise exception 'Cannot void this invoice because it has purchase returns';
  end if;
  if exists(select 1 from public.installments where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id) then
    raise exception 'Cannot void this invoice because it has an installment schedule';
  end if;

  select count(*) into v_tx_count from public.cash_transactions
  where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id;
  if v_tx_count > 1 then
    raise exception 'Cannot void this invoice because it has additional supplier payments';
  end if;
  if v_invoice.paid_total > 0 and v_tx_count <> 1 then
    raise exception 'Cannot safely reverse the supplier payment; contact support';
  end if;

  select count(*) into v_stock_count from public.stock_movements
  where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id;
  if v_stock_count > 0 then
    -- Do not let a purchase cancellation drive stock below zero.
    if exists (
      select 1
      from (
        select product_id, warehouse_id, sum(quantity_delta) as invoice_quantity
        from public.stock_movements
        where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id
        group by product_id, warehouse_id
      ) original
      where (
        select coalesce(sum(sm.quantity_delta),0)
        from public.stock_movements sm
        where sm.owner_id=v_owner and sm.product_id=original.product_id
          and sm.warehouse_id=original.warehouse_id
      ) < original.invoice_quantity
    ) then
      raise exception 'Cannot void this purchase invoice because some purchased stock has already been consumed or returned';
    end if;

    insert into public.stock_movements(owner_id,product_id,warehouse_id,movement_type,quantity_delta,unit_cost,reference_type,reference_id,notes)
    select owner_id,product_id,warehouse_id,'adjustment',-quantity_delta,unit_cost,
           'purchase_invoice_void',p_invoice_id,'Reversal of purchase invoice #'||v_invoice.invoice_number::text
    from public.stock_movements
    where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id;
  end if;

  delete from public.cash_transactions
  where owner_id=v_owner and reference_type='purchase_invoice' and reference_id=p_invoice_id;

  update public.purchase_invoices
  set status='void', paid_total=0, payment_status='unpaid',
      notes=concat_ws(E'\n',nullif(notes,''),'تم إلغاء الفاتورة وعكس أثرها المحاسبي')
  where id=p_invoice_id and owner_id=v_owner;

  insert into public.audit_logs(owner_id,actor_id,action,entity_type,entity_id,summary,metadata)
  values(v_owner,auth.uid(),'void','purchase_invoice',p_invoice_id::text,
         'Voided purchase invoice #'||v_invoice.invoice_number::text,
         jsonb_build_object('invoice_number',v_invoice.invoice_number,'total',v_invoice.total));

  return jsonb_build_object('invoice_id',p_invoice_id,'invoice_number',v_invoice.invoice_number,'status','void');
end;
$$;

revoke all on function public.void_sales_invoice(uuid) from public, anon;
revoke all on function public.void_purchase_invoice(uuid) from public, anon;
grant execute on function public.void_sales_invoice(uuid) to authenticated;
grant execute on function public.void_purchase_invoice(uuid) to authenticated;
