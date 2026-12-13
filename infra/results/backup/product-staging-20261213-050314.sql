--
-- PostgreSQL database dump
--

\restrict rkostn7qEDgLAakIPbbCSBBhdBhloWBqGyWoIdzA8n32CJ2X4uZlbfquXaJS6tz

-- Dumped from database version 16.16
-- Dumped by pg_dump version 16.16

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: products; Type: TABLE; Schema: public; Owner: product
--

CREATE TABLE public.products (
    id bigint NOT NULL,
    name character varying(255) NOT NULL,
    price numeric(12,2) NOT NULL,
    CONSTRAINT products_name_check CHECK ((length(TRIM(BOTH FROM name)) > 0)),
    CONSTRAINT products_price_check CHECK ((price >= (0)::numeric))
);


ALTER TABLE public.products OWNER TO product;

--
-- Name: products_id_seq; Type: SEQUENCE; Schema: public; Owner: product
--

ALTER TABLE public.products ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.products_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Data for Name: products; Type: TABLE DATA; Schema: public; Owner: product
--

COPY public.products (id, name, price) FROM stdin;
1	Ban phim co	850000.00
2	Chuot khong day	320000.00
3	Man hinh 24 inch	2900000.00
\.


--
-- Name: products_id_seq; Type: SEQUENCE SET; Schema: public; Owner: product
--

SELECT pg_catalog.setval('public.products_id_seq', 3, true);


--
-- Name: products products_pkey; Type: CONSTRAINT; Schema: public; Owner: product
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (id);


--
-- PostgreSQL database dump complete
--

\unrestrict rkostn7qEDgLAakIPbbCSBBhdBhloWBqGyWoIdzA8n32CJ2X4uZlbfquXaJS6tz

