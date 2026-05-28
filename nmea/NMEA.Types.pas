unit NMEA.Types;

{
  Common types for the NMEA 0183 parser.
}

interface

uses
  System.SysUtils;

type
  TNMEAStatus = (
    nsVoid,   // V — no valid fix
    nsActive  // A — valid fix
  );

  TNMEAFixQuality = (
    nfNoFix     = 0,
    nfGPS       = 1,
    nfDGPS      = 2,
    nfPPS       = 3,
    nfRTK       = 4,
    nfFloatRTK  = 5,
    nfEstimated = 6,
    nfManual    = 7,
    nfSimulated = 8
  );

  TNMEASentenceType = (
    nstUnknown,
    nstRMC,   // GPRMC / GNRMC — Recommended Minimum
    nstGGA,   // GPGGA / GNGGA — Fix data
    nstGLL,   // GPGLL / GNGLL — Geographic position
    nstVTG,   // GPVTG / GNVTG — Track made good and ground speed
    nstGSV    // GPGSV / GNGSV — Satellites in view
  );

  TGPRMCData = record
    TimeUTC:      TDateTime;   // time component (use Frac)
    DateUTC:      TDateTime;   // date component (use Trunc)
    Status:       TNMEAStatus;
    Latitude:     Double;      // decimal degrees; negative = South
    Longitude:    Double;      // decimal degrees; negative = West
    SpeedKnots:   Double;
    CourseDeg:    Double;      // track angle, degrees true
    MagVariation: Double;      // magnetic variation; negative = West

    function Timestamp: TDateTime;
  end;

  TGPGGAData = record
    TimeUTC:       TDateTime;
    Latitude:      Double;
    Longitude:     Double;
    FixQuality:    TNMEAFixQuality;
    NumSatellites: Integer;
    HDOP:          Double;
    AltitudeM:     Double;
    GeoidHeightM:  Double;
  end;

  TGPGLLData = record
    TimeUTC:   TDateTime;
    Latitude:  Double;
    Longitude: Double;
    Status:    TNMEAStatus;
  end;

  TGPVTGData = record
    CourseTrueDeg:     Double;
    CourseMagneticDeg: Double;
    SpeedKnots:        Double;
    SpeedKmH:          Double;
  end;

  ENMEAError    = class(Exception);
  ENMEAChecksum = class(ENMEAError);

implementation

function TGPRMCData.Timestamp: TDateTime;
begin
  Result := Trunc(DateUTC) + Frac(TimeUTC);
end;

end.
