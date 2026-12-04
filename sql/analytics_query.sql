-- ============================================================
-- E-COMMERCE LAKEHOUSE | GOLD-LAYER DASHBOARD ANALYTICS
-- Catalog : ecommerce_dev
-- Schema  : gold
--
-- Tables are referenced using the names confirmed in the Gold schema:
-- orders, order_items, order_payments, order_reviews, customers,
-- sellers, products, product_category_translations, geolocations.
--
-- Run each SELECT statement independently in Databricks SQL or Redash.
-- Each query is designed to power one dashboard tile / visualization.
--
-- Metric conventions:
--   * Item revenue = SUM(order_items.price); freight is excluded.
--   * Payment value = SUM(order_payments.payment_value); reported separately.
--   * Order counts use COUNT(DISTINCT order_id).
--   * Multi-row fact tables are aggregated before being joined where needed.
-- ============================================================


-- ------------------------------------------------------------
-- 1. EXECUTIVE OVERVIEW | KPI CARDS
-- Total orders, customers, item revenue, freight and payment value.
-- ------------------------------------------------------------
WITH item_metrics AS (
    SELECT
        COUNT(DISTINCT order_id) AS orders_with_items,
        SUM(price) AS total_item_revenue,
        SUM(freight_value) AS total_freight_value,
        SUM(price + freight_value) AS total_items_plus_freight
    FROM ecommerce_dev.gold.order_items
),
payment_metrics AS (
    SELECT
        SUM(payment_value) AS total_payment_value
    FROM ecommerce_dev.gold.order_payments
),
order_metrics AS (
    SELECT
        COUNT(DISTINCT order_id) AS total_orders,
        COUNT(DISTINCT CASE WHEN order_status = 'delivered' THEN order_id END) AS delivered_orders,
        COUNT(DISTINCT CASE WHEN order_status = 'canceled' THEN order_id END) AS canceled_orders
    FROM ecommerce_dev.gold.orders
),
customer_metrics AS (
    SELECT COUNT(DISTINCT customer_unique_id) AS total_customers
    FROM ecommerce_dev.gold.customers
)
SELECT
    o.total_orders,
    c.total_customers,
    i.total_item_revenue,
    i.total_freight_value,
    p.total_payment_value,
    o.delivered_orders,
    o.canceled_orders,
    ROUND(100.0 * o.delivered_orders / NULLIF(o.total_orders, 0), 2) AS delivered_order_rate_pct,
    ROUND(i.total_item_revenue / NULLIF(i.orders_with_items, 0), 2) AS average_order_value
FROM order_metrics o
CROSS JOIN customer_metrics c
CROSS JOIN item_metrics i
CROSS JOIN payment_metrics p;


-- ------------------------------------------------------------
-- 2. MONTHLY SALES TREND
-- Use as a line chart: purchase month vs item revenue.
-- ------------------------------------------------------------
WITH order_item_sales AS (
    SELECT order_id, SUM(price) AS item_revenue
    FROM ecommerce_dev.gold.order_items
    GROUP BY order_id
)
SELECT
    DATE_TRUNC('MONTH', o.order_purchase_timestamp) AS order_month,
    COUNT(DISTINCT o.order_id) AS total_orders,
    ROUND(SUM(COALESCE(s.item_revenue, 0)), 2) AS total_item_revenue
FROM ecommerce_dev.gold.orders o
LEFT JOIN order_item_sales s
    ON o.order_id = s.order_id
GROUP BY DATE_TRUNC('MONTH', o.order_purchase_timestamp)
ORDER BY order_month;


-- ------------------------------------------------------------
-- 3. MONTHLY ORDER VOLUME
-- Use as a bar chart: month vs number of orders.
-- ------------------------------------------------------------
SELECT
    DATE_TRUNC('MONTH', order_purchase_timestamp) AS order_month,
    COUNT(DISTINCT order_id) AS total_orders
FROM ecommerce_dev.gold.orders
GROUP BY DATE_TRUNC('MONTH', order_purchase_timestamp)
ORDER BY order_month;


-- ------------------------------------------------------------
-- 4. ORDER STATUS DISTRIBUTION
-- Use as a pie / donut chart.
-- ------------------------------------------------------------
SELECT
    order_status,
    COUNT(DISTINCT order_id) AS total_orders,
    ROUND(
        100.0 * COUNT(DISTINCT order_id)
        / SUM(COUNT(DISTINCT order_id)) OVER (),
        2
    ) AS order_percentage
FROM ecommerce_dev.gold.orders
GROUP BY order_status
ORDER BY total_orders DESC;


-- ------------------------------------------------------------
-- 5. TOP 10 PRODUCT CATEGORIES BY ITEM REVENUE
-- Uses category translation when an English category is available.
-- ------------------------------------------------------------
WITH category_sales AS (
    SELECT
        p.product_category_name,
        SUM(oi.price) AS item_revenue,
        COUNT(DISTINCT oi.order_id) AS total_orders,
        SUM(1) AS total_order_items
    FROM ecommerce_dev.gold.order_items oi
    INNER JOIN ecommerce_dev.gold.products p
        ON oi.product_id = p.product_id
    GROUP BY p.product_category_name
)
SELECT
    COALESCE(t.product_category_name_english, cs.product_category_name, 'unknown') AS product_category,
    ROUND(cs.item_revenue, 2) AS item_revenue,
    cs.total_orders,
    cs.total_order_items
FROM category_sales cs
LEFT JOIN ecommerce_dev.gold.product_category_translations t
    ON cs.product_category_name = t.product_category_name
ORDER BY cs.item_revenue DESC
LIMIT 10;


-- ------------------------------------------------------------
-- 6. TOP 10 PRODUCTS BY ITEM REVENUE
-- ------------------------------------------------------------
SELECT
    oi.product_id,
    COALESCE(t.product_category_name_english, p.product_category_name, 'unknown') AS product_category,
    COUNT(DISTINCT oi.order_id) AS total_orders,
    COUNT(*) AS units_sold,
    ROUND(SUM(oi.price), 2) AS item_revenue,
    ROUND(SUM(oi.freight_value), 2) AS freight_revenue
FROM ecommerce_dev.gold.order_items oi
LEFT JOIN ecommerce_dev.gold.products p
    ON oi.product_id = p.product_id
LEFT JOIN ecommerce_dev.gold.product_category_translations t
    ON p.product_category_name = t.product_category_name
GROUP BY
    oi.product_id,
    COALESCE(t.product_category_name_english, p.product_category_name, 'unknown')
ORDER BY item_revenue DESC
LIMIT 10;


-- ------------------------------------------------------------
-- 7. CUSTOMER STATE PERFORMANCE
-- Revenue is aggregated at order level before joining customer data.
-- ------------------------------------------------------------
WITH order_item_sales AS (
    SELECT order_id, SUM(price) AS item_revenue
    FROM ecommerce_dev.gold.order_items
    GROUP BY order_id
)
SELECT
    c.customer_state,
    COUNT(DISTINCT o.order_id) AS total_orders,
    COUNT(DISTINCT c.customer_unique_id) AS unique_customers,
    ROUND(SUM(COALESCE(s.item_revenue, 0)), 2) AS item_revenue
FROM ecommerce_dev.gold.orders o
INNER JOIN ecommerce_dev.gold.customers c
    ON o.customer_id = c.customer_id
LEFT JOIN order_item_sales s
    ON o.order_id = s.order_id
GROUP BY c.customer_state
ORDER BY item_revenue DESC;


-- ------------------------------------------------------------
-- 8. NEW VS REPEAT CUSTOMERS
-- Customer identity is based on customer_unique_id, not customer_id.
-- ------------------------------------------------------------
WITH customer_order_counts AS (
    SELECT
        c.customer_unique_id,
        COUNT(DISTINCT o.order_id) AS order_count
    FROM ecommerce_dev.gold.customers c
    INNER JOIN ecommerce_dev.gold.orders o
        ON c.customer_id = o.customer_id
    GROUP BY c.customer_unique_id
)
SELECT
    CASE
        WHEN order_count = 1 THEN 'One-time customer'
        ELSE 'Repeat customer'
    END AS customer_type,
    COUNT(*) AS total_customers,
    SUM(order_count) AS total_orders
FROM customer_order_counts
GROUP BY
    CASE
        WHEN order_count = 1 THEN 'One-time customer'
        ELSE 'Repeat customer'
    END
ORDER BY total_customers DESC;


-- ------------------------------------------------------------
-- 9. TOP 10 SELLERS BY ITEM REVENUE
-- ------------------------------------------------------------
SELECT
    s.seller_id,
    s.seller_city,
    s.seller_state,
    COUNT(DISTINCT oi.order_id) AS total_orders,
    COUNT(*) AS items_sold,
    ROUND(SUM(oi.price), 2) AS item_revenue,
    ROUND(SUM(oi.freight_value), 2) AS freight_value
FROM ecommerce_dev.gold.order_items oi
INNER JOIN ecommerce_dev.gold.sellers s
    ON oi.seller_id = s.seller_id
GROUP BY s.seller_id, s.seller_city, s.seller_state
ORDER BY item_revenue DESC
LIMIT 10;


-- ------------------------------------------------------------
-- 10. PAYMENT TYPE ANALYSIS
-- Payment values are summed from the payments fact table.
-- ------------------------------------------------------------
SELECT
    payment_type,
    COUNT(DISTINCT order_id) AS total_orders,
    COUNT(*) AS payment_records,
    ROUND(SUM(payment_value), 2) AS total_payment_value,
    ROUND(AVG(payment_value), 2) AS average_payment_value
FROM ecommerce_dev.gold.order_payments
GROUP BY payment_type
ORDER BY total_payment_value DESC;


-- ------------------------------------------------------------
-- 11. PAYMENT INSTALLMENT ANALYSIS
-- ------------------------------------------------------------
SELECT
    payment_installments,
    COUNT(DISTINCT order_id) AS total_orders,
    ROUND(SUM(payment_value), 2) AS total_payment_value
FROM ecommerce_dev.gold.order_payments
GROUP BY payment_installments
ORDER BY payment_installments;


-- ------------------------------------------------------------
-- 12. DELIVERY PERFORMANCE OVERALL
-- Delivered orders only; duration is purchase-to-customer-delivery.
-- ------------------------------------------------------------
SELECT
    COUNT(DISTINCT order_id) AS delivered_orders,
    ROUND(
        AVG(
            DATEDIFF(
                CAST(order_delivered_customer_date AS DATE),
                CAST(order_purchase_timestamp AS DATE)
            )
        ),
        2
    ) AS average_delivery_days,
    ROUND(
        MIN(
            DATEDIFF(
                CAST(order_delivered_customer_date AS DATE),
                CAST(order_purchase_timestamp AS DATE)
            )
        ),
        2
    ) AS minimum_delivery_days,
    ROUND(
        MAX(
            DATEDIFF(
                CAST(order_delivered_customer_date AS DATE),
                CAST(order_purchase_timestamp AS DATE)
            )
        ),
        2
    ) AS maximum_delivery_days
FROM ecommerce_dev.gold.orders
WHERE order_status = 'delivered'
  AND order_delivered_customer_date IS NOT NULL
  AND order_purchase_timestamp IS NOT NULL;


-- ------------------------------------------------------------
-- 13. MONTHLY DELIVERY PERFORMANCE
-- ------------------------------------------------------------
SELECT
    DATE_TRUNC('MONTH', order_purchase_timestamp) AS order_month,
    COUNT(DISTINCT order_id) AS delivered_orders,
    ROUND(
        AVG(
            DATEDIFF(
                CAST(order_delivered_customer_date AS DATE),
                CAST(order_purchase_timestamp AS DATE)
            )
        ),
        2
    ) AS average_delivery_days
FROM ecommerce_dev.gold.orders
WHERE order_status = 'delivered'
  AND order_delivered_customer_date IS NOT NULL
  AND order_purchase_timestamp IS NOT NULL
GROUP BY DATE_TRUNC('MONTH', order_purchase_timestamp)
ORDER BY order_month;


-- ------------------------------------------------------------
-- 14. CUSTOMER REVIEW SCORE DISTRIBUTION
-- review_score is cast because the ER diagram lists it as varchar.
-- ------------------------------------------------------------
SELECT
    CAST(review_score AS INT) AS review_score,
    COUNT(*) AS total_reviews,
    ROUND(
        100.0 * COUNT(*)
        / SUM(COUNT(*)) OVER (),
        2
    ) AS review_percentage
FROM ecommerce_dev.gold.order_reviews
WHERE review_score IS NOT NULL
  AND TRIM(review_score) <> ''
  AND TRY_CAST(review_score AS INT) IS NOT NULL
GROUP BY CAST(review_score AS INT)
ORDER BY review_score;


-- ------------------------------------------------------------
-- 15. AVERAGE REVIEW SCORE BY PRODUCT CATEGORY
-- Reviews are first reduced to one row per order to avoid multiplying
-- review rows by the number of items in an order.
-- ------------------------------------------------------------
WITH order_review_scores AS (
    SELECT
        order_id,
        AVG(TRY_CAST(review_score AS DOUBLE)) AS average_order_review_score
    FROM ecommerce_dev.gold.order_reviews
    WHERE TRY_CAST(review_score AS DOUBLE) IS NOT NULL
    GROUP BY order_id
),
category_order_items AS (
    SELECT
        oi.order_id,
        p.product_category_name,
        SUM(oi.price) AS item_revenue
    FROM ecommerce_dev.gold.order_items oi
    INNER JOIN ecommerce_dev.gold.products p
        ON oi.product_id = p.product_id
    GROUP BY oi.order_id, p.product_category_name
)
SELECT
    COALESCE(t.product_category_name_english, ci.product_category_name, 'unknown') AS product_category,
    ROUND(AVG(r.average_order_review_score), 2) AS average_review_score,
    COUNT(DISTINCT ci.order_id) AS reviewed_orders,
    ROUND(SUM(ci.item_revenue), 2) AS item_revenue
FROM category_order_items ci
INNER JOIN order_review_scores r
    ON ci.order_id = r.order_id
LEFT JOIN ecommerce_dev.gold.product_category_translations t
    ON ci.product_category_name = t.product_category_name
GROUP BY COALESCE(t.product_category_name_english, ci.product_category_name, 'unknown')
ORDER BY average_review_score DESC;


-- ------------------------------------------------------------
-- 16. SELLER STATE PERFORMANCE
-- ------------------------------------------------------------
SELECT
    s.seller_state,
    COUNT(DISTINCT s.seller_id) AS total_sellers,
    COUNT(DISTINCT oi.order_id) AS total_orders,
    ROUND(SUM(oi.price), 2) AS item_revenue
FROM ecommerce_dev.gold.sellers s
INNER JOIN ecommerce_dev.gold.order_items oi
    ON s.seller_id = oi.seller_id
GROUP BY s.seller_state
ORDER BY item_revenue DESC;


-- ------------------------------------------------------------
-- 17. DAILY SALES TREND
-- Useful for a date-filtered dashboard or daily trend chart.
-- ------------------------------------------------------------
WITH order_item_sales AS (
    SELECT order_id, SUM(price) AS item_revenue
    FROM ecommerce_dev.gold.order_items
    GROUP BY order_id
)
SELECT
    CAST(o.order_purchase_timestamp AS DATE) AS order_date,
    COUNT(DISTINCT o.order_id) AS total_orders,
    ROUND(SUM(COALESCE(s.item_revenue, 0)), 2) AS item_revenue
FROM ecommerce_dev.gold.orders o
LEFT JOIN order_item_sales s
    ON o.order_id = s.order_id
GROUP BY CAST(o.order_purchase_timestamp AS DATE)
ORDER BY order_date;


-- ------------------------------------------------------------
-- 18. PRODUCT CATEGORY UNITS SOLD
-- ------------------------------------------------------------
SELECT
    COALESCE(t.product_category_name_english, p.product_category_name, 'unknown') AS product_category,
    COUNT(*) AS units_sold,
    COUNT(DISTINCT oi.order_id) AS total_orders,
    ROUND(SUM(oi.price), 2) AS item_revenue
FROM ecommerce_dev.gold.order_items oi
INNER JOIN ecommerce_dev.gold.products p
    ON oi.product_id = p.product_id
LEFT JOIN ecommerce_dev.gold.product_category_translations t
    ON p.product_category_name = t.product_category_name
GROUP BY COALESCE(t.product_category_name_english, p.product_category_name, 'unknown')
ORDER BY units_sold DESC;
