from scoring_engine.engine.basic_check import BasicCheck


class RangeMongoRealCheck(BasicCheck):
    # Optional stronger check for the 10.0.10.80 box. The seed uses a generic
    # tcp check by default; wire this up to prove the DB answers a ping.
    required_properties = []
    # {0}=host {1}=port ; double braces escape the JS object literal.
    CMD = "mongosh --host {0} --port {1} --eval 'db.runCommand({{ping:1}})' | grep -qi ok"

    def command_format(self, properties):
        return (self.host, self.port)
