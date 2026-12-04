from scoring_engine.engine.basic_check import BasicCheck


class RangeAdRealCheck(BasicCheck):
    required_properties = ["bind_dn"]
    # {0}=host:port {1}=bind_dn {2}=password(secret)
    CMD = "ldapwhoami -H ldap://{0} -x -D {1} -w {2}"
    def command_format(self, properties):
        acct = self.get_random_account()
        return (f"{self.host}:{self.port}", properties["bind_dn"],
                self.secret(acct.password))