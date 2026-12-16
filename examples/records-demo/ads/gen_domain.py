"""Generate domain.yaml, the demo's ADS domain (policy.alfa is the same policy, readable).

    python gen_domain.py

Attributes the plugin sends (kong.yml renames them): api.method (action), api.path and
record.recordId (resource), user.jwt (subject: the verified token). ADS adds the rest itself:
  - user.uid, user.role, user.department from the token (JWT parser connector);
  - record.owner, record.department, record.status from the records API (HTTP connector fetches
    record.json by record.recordId, the JSON parser connector reads the fields).
Policy (GET on records): managers read every record; employees read their department's records
and their own. Everything else is denied.
"""

from pathlib import Path

XS = "http://www.w3.org/2001/XMLSchema#"
F = "urn:oasis:names:tc:xacml:1.0:function:"
CAT = {"AccessSubject": "urn:oasis:names:tc:xacml:1.0:subject-category:access-subject",
       "Action": "urn:oasis:names:tc:xacml:3.0:attribute-category:action",
       "Resource": "urn:oasis:names:tc:xacml:3.0:attribute-category:resource"}
ATTRIBUTES = {  # id: category
    "user.jwt": "AccessSubject", "user.uid": "AccessSubject", "user.role": "AccessSubject",
    "user.department": "AccessSubject", "api.method": "Action", "api.path": "Resource",
    "record.recordId": "Resource", "record.json": "Resource", "record.owner": "Resource",
    "record.department": "Resource", "record.status": "Resource",
}
BASE = "http://axiomatics.com/demo/kong-records"


def xattr(attr: str) -> str:
    return (f'<xacmlAttribute Category="{CAT[ATTRIBUTES[attr]]}" AttributeId="{attr}" '
            f'DataType="{XS}string" Issuer=""/>')


def designator(attr: str) -> str:
    return (f'<xacml3:AttributeDesignator AttributeId="{attr}" Category="{CAT[ATTRIBUTES[attr]]}" '
            f'DataType="{XS}string" MustBePresent="false"/>')


def apply(fn: str, *args: str) -> str:
    return f'<xacml3:Apply FunctionId="{fn}">{"".join(args)}</xacml3:Apply>'


def is_(attr: str, value: str) -> str:
    return apply(F + "any-of", f'<xacml3:Function FunctionId="{F}string-equal"/>',
                 f'<xacml3:AttributeValue DataType="{XS}string">{value}</xacml3:AttributeValue>', designator(attr))


def same(a: str, b: str) -> str:
    return apply("urn:oasis:names:tc:xacml:3.0:function:any-of-any", f'<xacml3:Function FunctionId="{F}string-equal"/>',
                 designator(a), designator(b))


def rule(rid: str, effect: str, cond: str | None = None) -> str:
    c = f"<xacml3:Condition>{cond}</xacml3:Condition>" if cond else ""
    return f'<xacml3:Rule Effect="{effect}" RuleId="{BASE}/{rid}"><xacml3:Target/>{c}</xacml3:Rule>'


POLICY = (
    f'<xacml3:Policy xmlns:xacml3="urn:oasis:names:tc:xacml:3.0:core:schema:wd-17" PolicyId="{BASE}/records" '
    'RuleCombiningAlgId="urn:oasis:names:tc:xacml:3.0:rule-combining-algorithm:deny-unless-permit" Version="1.0">'
    "<xacml3:Description>Records: managers read all, employees their department's and their own</xacml3:Description>"
    "<xacml3:Target/>"
    + rule("managerReads", "Permit", apply(F + "and", is_("api.method", "GET"), is_("user.role", "manager")))
    + rule("employeeReadsDepartment", "Permit", apply(F + "and", is_("api.method", "GET"), is_("user.role", "employee"),
                                                     same("record.department", "user.department")))
    + rule("employeeReadsOwn", "Permit", apply(F + "and", is_("api.method", "GET"), is_("user.role", "employee"),
                                              same("record.owner", "user.uid")))
    + "</xacml3:Policy>"
)

JWT = f"""<?xml version="1.0" encoding="UTF-8"?>
<configuration xmlns="http://www.axiomatics.com/attributeconnector/parser/jwt/configuration" identifier="userToken">
  <source>{xattr("user.jwt")}</source>
  <!-- The Kong plugin verified the token (issuer, audience, signature, expiry) before sending it. -->
  <signature allowAny="true"/>
  <assertions/>
  <mapping>{xattr("user.uid")}<claim>sub</claim></mapping>
  <mapping>{xattr("user.role")}<claim>role</claim></mapping>
  <mapping>{xattr("user.department")}<claim>department</claim></mapping>
</configuration>"""

HTTP = f"""<?xml version="1.0" encoding="UTF-8"?>
<configuration xmlns="http://www.axiomatics.com/http.config" identifier="recordData">
  <connection>
    <url>http://records:8080/record/{{0}}</url>
    <connectionKey>{xattr("record.recordId").replace(' Issuer=""', '')}</connectionKey>
    <method>GET</method>
  </connection>
  <mapping>{xattr("record.json")}</mapping>
</configuration>"""

PARSER = f"""<?xml version="1.0" encoding="UTF-8"?>
<configuration xmlns="http://www.axiomatics.com/attributeconnector/parser/json/configuration" identifier="recordFields">
  <source>{xattr("record.json")}</source>
""" + "".join(f"""  <mapping>{xattr("record." + f)}<jsonPath>$.{f}</jsonPath><key>{xattr("record.recordId")}</key></mapping>
""" for f in ("owner", "department", "status")) + "</configuration>"


def block(text: str, indent: int) -> str:
    return "\n".join(" " * indent + line for line in text.splitlines())


def main() -> None:
    attrs = "".join(f"  {a}:\n    xacmlId: {a}\n    category: {c}\n    datatype: string\n" for a, c in ATTRIBUTES.items())
    connectors = ""
    for name, cls, provides, conf in (
        ("userToken", "com.axiomatics.attributeconnector.parser.jwt.ConnectorModule", ["user.uid", "user.role", "user.department"], JWT),
        ("recordData", "com.axiomatics.attributeconnector.http.ConnectorModule", ["record.json"], HTTP),
        ("recordFields", "com.axiomatics.attributeconnector.parser.json.ConnectorModule", ["record.owner", "record.department", "record.status"], PARSER),
    ):
        connectors += (f"  {name}:\n    className: {cls}\n    provides: [{', '.join(provides)}]\n"
                       f"    configurationString: |\n{block(conf, 6)}\n")
    out = (
        "# Generated by gen_domain.py; edit that, not this file. Readable policy: policy.alfa.\n"
        "identity: kong-records-demo\n"
        f"attributes:\n{attrs}"
        f"attributeConnectors:\n{connectors}"
        f"policy:\n  mainPolicyId: {BASE}/records\n  xacmlSpecifications:\n    - |\n{block(POLICY, 6)}\n"
    )
    Path(__file__).with_name("domain.yaml").write_text(out)
    print("wrote domain.yaml")


if __name__ == "__main__":
    main()
