from scoring_engine.engine.basic_check import BasicCheck


class RangeWebRealCheck(BasicCheck):
    required_properties = ["uri", "expected_text"]
    # {0}=full url {1}=expected_text ; no secret
    CMD = "curl -fsS {0} | grep -Fq {1}"
    def command_format(self, properties):
        return (f"http://{self.host}:{self.port}{properties['uri']}",
                properties["expected_text"])