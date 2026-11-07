# Diagnosis tree: "web cannot reach db"
Student 136651254 | namespace clinic-136651254

## Step 0 - Confirm the symptom
Command:
Output that confirms it:

## Step 1 - Does the db Service name resolve?
Command:
- If it FAILS -> go to Branch A
- If it RESOLVES -> go to Branch B

## Branch A - Name does NOT resolve
### A1. Is the Service there under its proper name?
Command:
Output that means "Service missing/renamed":
Layer:
Repair (runbook 5a):

### A2. Service exists, but does CoreDNS work at all?
Command:
Output that means "CoreDNS broken":
Layer:
Further checks:
Repair (runbook 5f):

## Branch B - Name resolves, but connection fails
### B1. Does the Service have Endpoints?
Command:
- Empty -> B2
- Populated -> B3

### B2. Endpoints empty - why?
Command:
Output that means "selector/label mismatch":
Layer:
Repair (runbook 5b or 5c):

Output that means "pods down or unready":
Layer:
Repair (runbook 5d or 5e):

### B3. Endpoints populated but still failing - network layer
Commands:
What to look for:
Layer:

## Quick reference: web log message -> branch
| Web log says | Go to |
|---|---|
| | |
