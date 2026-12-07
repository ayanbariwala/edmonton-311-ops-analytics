# Data profile: Edmonton 311 Requests (q7ua-agfg)
Generated 2026-12-07.

## Columns
Published by the API: `count, date_closed, date_created, interaction_channel, month, month_number, nbhd_latitude, nbhd_location, nbhd_longitude, neighbourhood, neighbourhood_id, referral_type, request_status, row_id, service_area, service_area_service_category, service_area_service_description, service_category, service_category_service_area, service_description, status_detail, ward, ward_latitude, ward_location, ward_longitude, year`

**Expected but missing:** none

## Size and coverage
* Rows: **3,584,684**
* Created from 2023-01-01T00:04:03.000 to 2026-12-06T23:42:38.000

### Rows per year
| year | n |
|---|---|
| 2023 | 910385 |
| 2024 | 895874 |
| 2025 | 900513 |
| 2026 | 877912 |

## Missing values (share of rows)
* `date_closed`: 33,845 (0.9%)
* `ward`: 2,247,384 (62.7%)
* `neighbourhood`: 2,247,078 (62.7%)
* `service_category`: 30,797 (0.9%)
* `status_detail`: 2,856,257 (79.7%)

## Top values: `request_status`
| request_status | n |
|---|---|
| Closed | 3551185 |
| Open | 33499 |

## Top values: `referral_type`
| referral_type | n |
|---|---|
| Full Service | 2055979 |
| Referral | 1502745 |
| (null) | 25960 |

## Top values: `interaction_channel`
| interaction_channel | n |
|---|---|
| Phone Call | 2698610 |
| Mobile App | 751113 |
| Web Form | 72273 |
| ESRI MAP | 46807 |
| Email | 15881 |

## Top values: `ward`
| ward | n |
|---|---|
| (null) | 2247384 |
| Métis | 163519 |
| O-day'min | 147871 |
| papastew | 135681 |
| Nakota Isga | 123334 |
| Anirniq | 109852 |
| sipiwiyiniwak | 107437 |
| Karhiio | 105046 |
| Dene | 90533 |
| Sspomitapi | 89489 |
| Ipiihkoohkanipiaohtsi | 88657 |
| tastawiyiniwak | 88244 |
| pihêsiwin | 87637 |

## Top values: `service_area`
| service_area | n |
|---|---|
| Transit | 428693 |
| Recreation  and  Leisure Centres | 366211 |
| TAX - Taxation | 336718 |
| Parking Enforcement | 289067 |
| Waste | 268404 |
| Roadway Maintenance | 267913 |
| Building and Mechanical | 195967 |
| Traffic | 172064 |
| Community Standards - Muni. Enforcement | 159628 |
| 311 Call Centre | 91895 |
| Dropped/Non Service Calls | 81509 |
| Attractions | 78420 |
| Park Rangers | 74465 |
| Animal Care | 70962 |
| Non Municipal Services | 58390 |
| Parks | 57783 |
| Other Municipal Services | 57091 |
| Animal Control | 56108 |
| Forestry | 52582 |
| Community Standards - Peace Officers | 44683 |
| Development | 36922 |
| Business Licenses | 33396 |
| (null) | 30797 |
| Police | 30492 |
| Development Services | 30234 |

## Top values: `service_category`
| service_category | n |
|---|---|
| General Information | 471259 |
| Routes  and  Schedules | 255967 |
| Public Parking Complaints | 250750 |
| General Inquiry | 206972 |
| Collection  and  Disposal Services | 198924 |
| Bylaw Complaints | 171921 |
| Monthly Payment Plan | 138715 |
| Tax Account - Inquiries/Requests | 132784 |
| Programs - Recreational | 100606 |
| Maintenance - Snow  and  Ice | 88544 |
| Permits - Development | 73933 |
| Fare Products | 61397 |
| Traffic Signals  and  Street Lights | 59967 |
| Facility Bookings  and  Rentals | 59415 |
| Encampments | 55736 |
| Programs - Environmental | 55563 |
| Inspections - Plumbing  and  Gas | 53282 |
| Follow Up | 46345 |
| Potholes | 45103 |
| Animal Complaints | 42269 |
| Litter | 40981 |
| Inspections - Electrical | 37470 |
| Lost  and  Found | 36474 |
| Licensing | 30831 |
| (null) | 30797 |

## Top values: `status_detail`
| status_detail | n |
|---|---|
| (null) | 2856257 |
| Citizen Complied | 114979 |
| Vehicle Gone Upon Arrival | 80068 |
| Does Not Meet Bylaw Offence Standards | 72060 |
| Duplicate Request Exists | 53574 |
| Citizen Contacted | 44723 |
| Duplicate Request | 42863 |
| Duplicate Request - See Related Ticket in Details | 39773 |
| Enforcement Action Taken | 33421 |
| Assessed-No Action Required | 29101 |
| 311 Redirecting to Other Business Area | 21598 |
| Attempted to Contact Citizen | 21445 |
| Violation Remedied | 19121 |
| Deferred-Future Work Planned. | 17428 |
| More Information Required, Please Call 311 | 15935 |
| Work to be completed as per online schedule | 12865 |
| File Already under Investigation | 11813 |
| Work Planned-Route/Schedule Dependent | 10535 |
| Warning Issued, No Further Action at this Time | 8872 |
| Investigation Concluded | 8009 |
| Unable to Contact Complainant | 7201 |
| Sent for Clean-Up | 7197 |
| Non-City Service or Location | 5994 |
| Reported on same day - must submit after 10pm | 5903 |
| Redirected to External Organization | 5719 |

## Things to decide after reading this
* Which `request_status` values mean closed? (the SQL load treats 'Open' and 'In Progress' as open)
* Does `referral_type` separate questions answered on the phone from work sent to crews? If so, SLA analysis should focus on the referred work.
* Which service categories are big enough to forecast weekly (aim for 20+ requests a week)?