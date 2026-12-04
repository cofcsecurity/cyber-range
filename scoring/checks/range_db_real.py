from scoring_engine.engine.basic_check import BasicCheck


class RangeDbRealCheck(BasicCheck):
    required_properties = ["database", "table"]
    # {0}=host {1}=port {2}=user {3}=db {4}=table {5}=password (SE secret).
    # The mysql client takes the port with -P (not embedded in -h).
    CMD = ("mysql -h {0} -P {1} -u {2} -p{5} {3} -N -e "
           "\"SELECT COUNT(*) FROM {4}\" | grep -qE '^[1-9]'")

    def command_format(self, properties):
        acct = self.get_random_account()
        return (self.host, self.port, acct.username,
                properties["database"], properties["table"],
                self.secret(acct.password))
