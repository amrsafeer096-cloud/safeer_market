-- Granular preparer permissions: switch/reassign order and official hold.
-- Additive: extend the permission allow-list only (no DROP/DELETE/TRUNCATE).

create or replace function public.all_admin_permissions()
returns text[]
language sql
immutable
as $$
  select array[
    'receive_orders',
    'can_set_delivery_fee',
    'order_status',
    'search_orders',
    'view_reports',
    'export_reports',
    'manage_system',
    'manage_products',
    'manage_magazines',
    'manage_support',
    'send_notifications',
    'approve_subscriptions',
    'manage_customers',
    'delete_customers',
    'manage_preparers',
    'manage_drivers',
    'manage_users',
    'manage_zones',
    'start_prep',
    'finish_prep',
    'assign_driver',
    'cancel_order',
    'send_alternatives',
    'edit_orders',
    'can_switch_order',
    'can_hold_order'
  ]::text[];
$$;

notify pgrst, 'reload schema';
