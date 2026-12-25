import io
import json
import unittest
import urllib.error
from unittest.mock import MagicMock, patch

from corbel import CorbelClient, Query, StreamingBulkIndexer

class TestQueryBuilder(unittest.TestCase):
    def test_bool_builder_snapshots_clauses_on_insertion(self):
        clause = Query.match("body", "before")
        builder = Query.bool().must(clause).filter(clause).should(clause).must_not(clause)
        clause["match"]["body"]["query"] = "after"
        built = builder.build()["bool"]
        for key in ("must", "filter", "should", "must_not"):
            self.assertEqual(built[key][0]["match"]["body"]["query"], "before")
        built["must"][0]["match"]["body"]["query"] = "changed"
        self.assertEqual(builder.build()["bool"]["must"][0]["match"]["body"]["query"], "before")

    def test_term_query(self):
        q = Query.term("title", "database", boost=2.0)
        self.assertEqual(q, {
            "term": {
                "title": {
                    "value": "database",
                    "boost": 2.0,
                }
            }
        })

    def test_term_value_is_detached_from_caller(self):
        value = {"nested": [1, 2]}
        query = Query.term("data", value)
        value["nested"].append(3)
        self.assertEqual(query["term"]["data"]["value"], {"nested": [1, 2]})

    def test_match_query(self):
        q = Query.match("body", "search engine")
        self.assertEqual(q, {
            "match": {
                "body": {
                    "query": "search engine",
                    "boost": 1.0,
                }
            }
        })

    def test_range_query(self):
        q = Query.range("price", gte=10, lt=100)
        self.assertEqual(q, {
            "range": {
                "price": {
                    "boost": 1.0,
                    "gte": 10,
                    "lt": 100,
                }
            }
        })

    def test_knn_preserves_embedding_when_input_buffer_is_reused(self):
        embedding = [0.1, 0.2, 0.3]
        first = Query.knn("embedding", embedding)
        embedding[:] = [0.4, 0.5, 0.6]
        second = Query.knn("embedding", embedding)
        self.assertEqual(first["knn"]["vector"], [0.1, 0.2, 0.3])
        second["knn"]["vector"][0] = 0.9
        self.assertEqual(embedding, [0.4, 0.5, 0.6])

    def test_knn_and_hybrid_queries(self):
        knn_q = Query.knn("embedding", [0.1, 0.2, 0.3], k=5)
        self.assertEqual(knn_q, {
            "knn": {
                "field": "embedding",
                "vector": [0.1, 0.2, 0.3],
                "k": 5,
                "ef_search": 64,
            }
        })

        lex_q = Query.match("title", "quantization")
        hybrid_q = Query.hybrid(lex_q, knn_q, mode="rrf", alpha=0.7, rrf_k=60)
        self.assertEqual(hybrid_q["hybrid"]["mode"], "rrf")
        self.assertEqual(hybrid_q["hybrid"]["alpha"], 0.7)

    def test_composite_query_snapshots(self):
        from copy import deepcopy
        left = Query.match("title", "old")
        right = Query.knn("embedding", [0.1, 0.2])
        span = Query.span_term("body", "old")
        clauses = [span]
        functions = [{"weight": 2}]
        composites = [
            Query.hybrid(left, right),
            Query.span_near(clauses),
            Query.span_or(clauses),
            Query.span_not(span, span),
            Query.span_first(span, 1),
            Query.function_score(left, functions),
        ]
        before = deepcopy(composites)
        left["match"]["title"]["query"] = "new"
        right["knn"]["vector"][0] = 9
        span["span_term"]["term"] = "new"
        clauses.clear()
        functions[0]["weight"] = 99
        for actual, expected in zip(composites, before):
            with self.subTest(query=next(iter(actual))):
                self.assertEqual(actual, expected)
        composites[0]["hybrid"]["lexical"]["match"]["title"]["query"] = "other"
        self.assertEqual(left["match"]["title"]["query"], "new")

    def test_geospatial_queries(self):
        dist_q = Query.geo_distance("location", 37.7749, -122.4194, distance_km=5.0)
        self.assertEqual(dist_q, {
            "geo_distance": {
                "location": {
                    "lat": 37.7749,
                    "lon": -122.4194,
                    "distance_km": 5.0,
                }
            }
        })

        bbox_q = Query.geo_bounding_box("location", 40.0, -75.0, 39.0, -74.0)
        self.assertIn("geo_bounding_box", bbox_q)
        self.assertEqual(bbox_q["geo_bounding_box"]["location"]["top_left"]["lat"], 40.0)

        poly_q = Query.geo_polygon("location", [(0.0, 0.0), (0.0, 1.0), (1.0, 0.0)])
        self.assertIn("geo_polygon", poly_q)
        self.assertEqual(len(poly_q["geo_polygon"]["location"]["points"]), 3)

    def test_span_queries(self):
        st1 = Query.span_term("body", "neural")
        st2 = Query.span_term("body", "networks")
        near_q = Query.span_near([st1, st2], slop=2, in_order=True)
        self.assertEqual(near_q["span_near"]["slop"], 2)
        self.assertTrue(near_q["span_near"]["in_order"])

        or_q = Query.span_or([st1, st2])
        self.assertEqual(len(or_q["span_or"]["clauses"]), 2)

        not_q = Query.span_not(include=st1, exclude=st2, pre=1, post=1)
        self.assertEqual(not_q["span_not"]["pre"], 1)

        first_q = Query.span_first(match=st1, end=3)
        self.assertEqual(first_q["span_first"]["end"], 3)

    def test_function_score_query(self):
        base = Query.match("content", "machine learning")
        funcs = [
            {"field_value_factor": {"field": "votes", "factor": 1.2, "modifier": "sqrt"}},
            {"decay": {"field": "timestamp", "origin": 1000.0, "scale": 50.0, "type": "gauss"}},
        ]
        fs = Query.function_score(
            query=base,
            functions=funcs,
            boost_mode="multiply",
            score_mode="sum",
            max_boost=10.0,
            min_score=0.5,
        )
        self.assertEqual(fs["function_score"]["boost_mode"], "multiply")
        self.assertEqual(fs["function_score"]["score_mode"], "sum")
        self.assertEqual(fs["function_score"]["max_boost"], 10.0)
        self.assertEqual(fs["function_score"]["min_score"], 0.5)

    def test_bool_build_returns_independent_query_snapshots(self):
        original_clause = {"term": {"field": "status", "value": "open"}}
        builder = Query.bool().must(original_clause)
        first = builder.build()
        builder.must(Query.term("status", "ready"))
        self.assertEqual(len(first["bool"]["must"]), 1)

        first["bool"]["must"][0]["term"]["value"] = "changed"
        self.assertEqual(original_clause["term"]["value"], "open")
        self.assertEqual(builder.build()["bool"]["must"][0]["term"]["value"], "open")

    def test_bool_query_builder(self):
        bq = (
            Query.bool()
            .must(Query.term("status", "published"))
            .filter(Query.range("price", lte=50))
            .should(Query.match("title", "sale"))
            .must_not(Query.term("out_of_stock", True))
            .minimum_should_match(1)
            .boost(1.5)
            .build()
        )
        self.assertEqual(bq["bool"]["boost"], 1.5)
        self.assertEqual(bq["bool"]["minimum_should_match"], 1)
        self.assertEqual(len(bq["bool"]["must"]), 1)
        self.assertEqual(len(bq["bool"]["filter"]), 1)
        self.assertEqual(len(bq["bool"]["should"]), 1)
        self.assertEqual(len(bq["bool"]["must_not"]), 1)

class TestStreamingBulkIndexer(unittest.TestCase):
    def test_format_ndjson(self):
        indexer = StreamingBulkIndexer()
        actions = [
            {"action": "index", "index": "articles", "id": "1", "document": {"title": "First"}},
            {"action": "delete", "index": "articles", "id": "2"},
        ]
        ndjson = indexer.format_ndjson(actions)
        lines = [json.loads(line) for line in ndjson.strip().split("\n")]
        self.assertEqual(len(lines), 3)
        self.assertEqual(lines[0], {"index": {"_index": "articles", "_id": "1"}})
        self.assertEqual(lines[1], {"title": "First"})
        self.assertEqual(lines[2], {"delete": {"_index": "articles", "_id": "2"}})

    def test_empty_iterable_has_no_ndjson_records(self):
        indexer = StreamingBulkIndexer()
        self.assertEqual(indexer.format_ndjson(iter(())), "")

    def test_chunk(self):
        indexer = StreamingBulkIndexer()
        items = list(range(10))
        chunks = list(indexer.chunk(items, batch_size=3))
        self.assertEqual(chunks, [[0, 1, 2], [3, 4, 5], [6, 7, 8], [9]])

class TestCorbelClient(unittest.TestCase):
    @patch("urllib.request.urlopen")
    def test_list_indices_requires_an_array_of_stats_objects(self, open_url):
        response = open_url.return_value.__enter__.return_value
        client = CorbelClient()
        for body in ({}, [], {"indices": None}, {"indices": {}}, {"indices": [1]}):
            with self.subTest(body=body):
                response.read.return_value = json.dumps(body).encode("utf-8")
                with self.assertRaisesRegex(ValueError, "indices array"):
                    client.list_indices()
        for records in ([], [{"name": "documents", "docs": 0}]):
            response.read.return_value = json.dumps({"indices": records}).encode("utf-8")
            self.assertEqual(client.list_indices(), records)
        self.assertTrue(open_url.call_args.args[0].full_url.endswith("/_cat/indices"))

    @patch("urllib.request.urlopen")
    def test_document_url_preserves_spaces_and_unicode(self, mock_urlopen):
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b'{"ok":true}'
        client = CorbelClient()
        for call, method in ((lambda: client.index("catalog", {"value": 1}, doc_id="café notes"), "PUT"),
                             (lambda: client.delete("catalog", "café notes"), "DELETE")):
            with self.subTest(method=method):
                self.assertEqual(call(), {"ok": True})
                request = mock_urlopen.call_args.args[0]
                self.assertEqual(request.get_method(), method)
                self.assertEqual(request.selector, "/catalog/_doc/caf%C3%A9%20notes")

    @patch("urllib.request.urlopen")
    def test_empty_explicit_id_cannot_create_an_unrelated_document(self, mock_urlopen):
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b'{}'
        client = CorbelClient()
        with self.assertRaisesRegex(ValueError, "document ID must not be empty"):
            client.index("catalog", {"value": 1}, doc_id="")
        mock_urlopen.assert_not_called()
        client.index("catalog", {"value": 1})
        request = mock_urlopen.call_args.args[0]
        self.assertEqual((request.get_method(), request.selector), ("POST", "/catalog/_doc"))

    @patch("urllib.request.urlopen")
    def test_empty_or_nonobject_bulk_is_rejected_before_request(self, mock_urlopen):
        client = CorbelClient()
        for actions in ([], [None], [{"index":"docs", "document":{}}, "bad"]):
            with self.subTest(actions=actions), self.assertRaisesRegex(ValueError, "bulk"):
                client.bulk(actions)
        mock_urlopen.assert_not_called()

    @patch("urllib.request.urlopen")
    def test_bulk_does_not_send_empty_explicit_index_or_create_id(self, mock_urlopen):
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b"{}"
        client = CorbelClient()
        for op in ("index", "create"):
            for id_key in ("_id", "id"):
                with self.subTest(op=op, id_key=id_key):
                    with self.assertRaisesRegex(ValueError, "document ID must not be empty"):
                        client.bulk([{"_op_type": op, "_index": "docs", id_key: "",
                                      "_source": {"name": "example"}}])
        mock_urlopen.assert_not_called()
        body = client.bulk_helper.format_ndjson([
            {"_op_type": "index", "_index": "docs", "_source": {"name": "generated"}},
            {"_op_type": "create", "_index": "docs", "_id": 0, "_source": {"name": "explicit"}},
        ])
        lines = [json.loads(line) for line in body.splitlines()]
        self.assertNotIn("_id", lines[0]["index"])
        self.assertEqual(lines[2]["create"]["_id"], "0")

    @patch("urllib.request.urlopen")
    def test_explicit_bulk_aliases_cannot_fall_through_to_another_target(self, mock_urlopen):
        client = CorbelClient()
        for action in (
            {"_index": "", "index": "different", "document": {}},
            {"_op_type": "", "action": "delete", "index": "docs", "id": "1"},
            {"_op_type": False, "index": "docs", "document": {}},
        ):
            with self.subTest(action=action), self.assertRaises(ValueError):
                client.bulk([{"index": "docs", "document": {}}, action])
        mock_urlopen.assert_not_called()
        body = client.bulk_helper.format_ndjson([
            {"_index": "primary", "index": "secondary", "_op_type": "index",
             "action": "delete", "id": "1", "document": {}},
        ])
        self.assertEqual(json.loads(body.splitlines()[0]), {"index": {"_index": "primary", "_id": "1"}})

    @patch("urllib.request.urlopen")
    def test_bulk_delete_requires_document_id_before_sending(self, mock_urlopen):
        client = CorbelClient()
        for action in ({"_op_type": "delete", "_index": "docs"},
                       {"action": "delete", "index": "docs", "id": ""}):
            with self.subTest(action=action):
                with self.assertRaisesRegex(ValueError, "bulk delete requires a document ID"):
                    client.bulk([{"_index": "docs", "_source": {"hello": "world"}}, action])
        mock_urlopen.assert_not_called()

    @patch("urllib.request.urlopen")
    def test_nonfinite_documents_are_rejected_before_any_request(self, mock_urlopen):
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b"{}"
        client = CorbelClient()
        for value in (float("nan"), float("inf"), -float("inf")):
            document = {"title": "Reading", "measurements": [1.0, value]}
            with self.subTest(value=value, endpoint="index"):
                with self.assertRaisesRegex(ValueError, "JSON compliant"):
                    client.index("readings", document)
            with self.subTest(value=value, endpoint="bulk"):
                with self.assertRaisesRegex(ValueError, "JSON compliant"):
                    client.bulk([
                        {"index": "readings", "document": {"title": "Valid first item"}},
                        {"index": "readings", "document": document},
                    ])
        mock_urlopen.assert_not_called()

    @patch("urllib.request.urlopen")
    def test_bulk_rejects_a_non_object_document_before_sending_the_batch(self, mock_urlopen):
        client = CorbelClient()
        for document in ([1, 2], "plain text", 42):
            with self.subTest(document=document), self.assertRaisesRegex(ValueError, "JSON object"):
                client.bulk([
                    {"index": "articles", "document": {"title": "Valid"}},
                    {"index": "articles", "document": document},
                ])
        mock_urlopen.assert_not_called()

    @patch("urllib.request.urlopen")
    def test_finite_documents_keep_json_and_ndjson_wire_formats(self, mock_urlopen):
        client = CorbelClient()
        document = {"measurements": [0.0, -2.5, None]}
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b"{}"
        client.index("readings", document)
        self.assertEqual(json.loads(mock_urlopen.call_args.args[0].data), document)
        client.bulk([{"index": "readings", "document": document}])
        body = mock_urlopen.call_args.args[0].data
        self.assertTrue(body.endswith(b"\n"))
        self.assertEqual([json.loads(line) for line in body.splitlines()], [
            {"index": {"_index": "readings"}}, document,
        ])

    @patch("urllib.request.urlopen")
    def test_proxy_error_preserves_http_status_and_closes_body(self, mock_urlopen):
        body = io.BytesIO(b"upstream caf\xe9 unavailable")
        failure = urllib.error.HTTPError(
            "http://localhost:9200/", 503, "Service Unavailable", {}, body
        )
        mock_urlopen.side_effect = failure
        with self.assertRaisesRegex(RuntimeError, "Corbel HTTP 503: upstream .* unavailable") as caught:
            CorbelClient().ping()
        self.assertIs(caught.exception.__cause__, failure)
        self.assertTrue(body.closed)

    @patch("urllib.request.urlopen")
    def test_metrics_returns_prometheus_text_without_json_parsing(self, mock_urlopen):
        scrape = "# HELP corbel_docs Total docs\n# TYPE corbel_docs gauge\ncorbel_docs 2\n"
        mock_urlopen.return_value.__enter__.return_value.read.return_value = scrape.encode("utf-8")
        self.assertEqual(CorbelClient().metrics(), scrape)
        request = mock_urlopen.call_args.args[0]
        self.assertTrue(request.full_url.endswith("/_metrics"))
        self.assertEqual(request.get_header("Accept"), "text/plain")

    @patch("urllib.request.urlopen")
    def test_ping_and_cluster_health(self, mock_urlopen):
        # Mock ping response
        mock_resp = MagicMock()
        mock_resp.read.return_value = json.dumps({"name": "corbel-node-1", "version": "1.0.0"}).encode("utf-8")
        mock_urlopen.return_value.__enter__.return_value = mock_resp

        client = CorbelClient(base_url="http://testnode:9200")
        res = client.ping()
        self.assertEqual(res["name"], "corbel-node-1")

    @patch("urllib.request.urlopen")
    def test_suggest_and_spellcheck(self, mock_urlopen):
        mock_resp = MagicMock()
        mock_resp.read.return_value = json.dumps({"suggestions": ["corbel", "corbell"]}).encode("utf-8")
        mock_urlopen.return_value.__enter__.return_value = mock_resp

        client = CorbelClient()
        res = client.suggest("my_index", "title", "corb", size=5)
        self.assertEqual(res["suggestions"], ["corbel", "corbell"])

        mock_resp.read.return_value = json.dumps({"correction": "neural network"}).encode("utf-8")
        spell_res = client.spellcheck("my_index", "neral netwrk")
        self.assertEqual(spell_res["correction"], "neural network")

class TestBulkBatchSize(unittest.TestCase):
    def test_chunk_requires_a_positive_integer_size(self):
        from corbel.bulk import StreamingBulkIndexer

        helper = StreamingBulkIndexer(chunk_size=2)
        self.assertEqual(list(helper.chunk(iter(range(5)))), [[0, 1], [2, 3], [4]])
        self.assertEqual(list(helper.chunk(iter(range(5)), 3)), [[0, 1, 2], [3, 4]])
        for invalid in (0, -1, 1.5, True):
            with self.subTest(size=invalid), self.assertRaisesRegex(ValueError, "positive integer"):
                list(helper.chunk(iter(range(5)), invalid))
        with self.assertRaisesRegex(ValueError, "positive integer"):
            list(StreamingBulkIndexer(0).chunk(iter(range(5))))

class TestSearchTransport(unittest.TestCase):
    @patch("urllib.request.urlopen")
    def test_search_does_not_send_an_unsupported_query_ast(self, mock_urlopen):
        # The HTTP endpoint reads "query", not "query_ast", and otherwise
        # defaults to "*". Refuse the AST before issuing that request.
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b'{"hits": {}}'
        with self.assertRaisesRegex(NotImplementedError, "query AST"):
            CorbelClient().search("articles", Query.term("title", "database"))
        mock_urlopen.assert_not_called()

    @patch("urllib.request.urlopen")
    def test_query_string_is_sent_under_the_supported_key(self, mock_urlopen):
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b'{"hits": {}}'
        self.assertEqual(CorbelClient().search("articles", "title:database", 3), {"hits": {}})
        request = mock_urlopen.call_args.args[0]
        self.assertEqual(json.loads(request.data), {"query": "title:database", "size": 3})


class TestUnsupportedBulkAction(unittest.TestCase):
    @patch("urllib.request.urlopen")
    def test_bulk_requires_an_index_for_every_action(self, mock_urlopen):
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b'{"errors":false,"items":[]}'
        client = CorbelClient()
        for action in (
            {"_op_type": "delete", "_id": "old"},
            {"_op_type": "index", "_index": "", "_source": {"title": "new"}},
            {"_op_type": "create", "_index": 12, "_source": {"title": "new"}},
        ):
            with self.subTest(action=action):
                with self.assertRaisesRegex(ValueError, "bulk action requires a nonempty index name"):
                    client.bulk([{"index": "docs", "document": {"title": "valid"}}, action])
        mock_urlopen.assert_not_called()

    @patch("corbel.client.urllib.request.urlopen")
    def test_unsupported_bulk_action_is_rejected_before_any_request(self, mock_urlopen):
        mock_urlopen.return_value.__enter__.return_value.read.return_value = b'{"errors":false,"items":[]}'
        client = CorbelClient()
        with self.assertRaisesRegex(ValueError, "unsupported bulk action: 'update'"):
            client.bulk([
                {"index": "articles", "document": {"title": "First"}},
                {"_op_type": "update", "index": "articles", "id": "1",
                 "document": {"title": "Changed"}},
            ])
        mock_urlopen.assert_not_called()

class TestDeleteDocumentId(unittest.TestCase):
    @patch("urllib.request.urlopen")
    def test_missing_delete_id_never_transmits(self, urlopen):
        urlopen.return_value.__enter__.return_value.read.return_value = b'{}'
        client = CorbelClient()
        for value in (None, ""):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "document ID"):
                client.delete("notes", value)
        urlopen.assert_not_called()

    @patch("urllib.request.urlopen")
    def test_valid_delete_ids_are_preserved(self, urlopen):
        urlopen.return_value.__enter__.return_value.read.return_value = b'{}'
        client = CorbelClient()
        for value, suffix in ((0, "0"), ("a/b", "a%2Fb"), ("None", "None")):
            client.delete("notes", value)
            self.assertTrue(urlopen.call_args.args[0].full_url.endswith("/_doc/" + suffix))

if __name__ == "__main__":
    unittest.main()
