"""Catalog and case lookups."""


def register(ctx):
    def run(sql):
        try:
            return ctx.query(sql)
        except Exception as e:
            raise ctx.SearchError(str(e))

    def search(q, cat):
        sql = "SELECT id, sku, name, price, blurb, category, icon FROM products WHERE name LIKE '%" + q + "%'"
        if cat:
            sql += " AND category='" + cat + "'"
        return run(sql + " ORDER BY id")

    def case_lookup(ref, email):
        return run("SELECT ref, customer, product, opened, status, last_note FROM support_cases "
                   "WHERE ref='" + ref + "' AND email='" + email + "'")

    ctx.hooks["product_search"] = search
    ctx.hooks["case_lookup"] = case_lookup
