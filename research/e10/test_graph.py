import unittest
from performance import graph, LINES


class GraphTest(unittest.TestCase):
    def test_scales(self):
        for scale in ["sound", "group", "syllable", "word", "phrase", "line", "section"]:
            a = ["a", "b", "c", "d", "e"]
            output = graph(a, ["a", "b", "a", "b", "d", "extra", None, "e"], scale)
            self.assertEqual(
                [x["action"] for x in output],
                ["match", "match", "repeat", "omit", "match", "insert", "unidentified", "match"],
            )
            self.assertEqual(output[2]["count"], 2)
            self.assertEqual(output[-1]["authored"], 4)

    def test_chant(self):
        g = graph(LINES, LINES + [LINES[-1]], "line")
        self.assertEqual((g[-1]["action"], g[-1]["authored"]), ("repeat", 3))
        self.assertEqual(len(LINES), 4)
