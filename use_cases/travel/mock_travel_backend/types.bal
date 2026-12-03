// Flight record
public type Flight record {|
    string flightId;
    string airline;
    string origin;
    string destination;
    string departureDate;
    string departureTime;
    string arrivalTime;
    decimal price;
    int availableSeats;
|};

// Hotel record
public type Hotel record {|
    string hotelId;
    string name;
    string city;
    decimal pricePerNight;
    decimal rating;
    int availableRooms;
|};

// Booking record — covers both flight and hotel bookings
public type Booking record {|
    string bookingId;
    string bookingType;   // "FLIGHT", "HOTEL"
    string referenceId;   // flightId or hotelId
    string customerName;
    string checkInDate?;  // hotel bookings only
    string checkOutDate?; // hotel bookings only
    string bookingDate;
    string status;        // "PENDING", "CONFIRMED", "CANCELLED"
|};

// Request types
public type FlightSearchRequest record {|
    string origin;
    string destination;
    string departureDate;
|};

public type HotelSearchRequest record {|
    string city;
    string checkInDate;
    string checkOutDate;
|};

public type FlightBookingRequest record {|
    string flightId;
    string customerName;
|};

public type HotelBookingRequest record {|
    string hotelId;
    string customerName;
    string checkInDate;
    string checkOutDate;
|};

public type BookingIdRequest record {|
    string bookingId;
|};

public type BookingUpdateRequest record {|
    string bookingId;
    string status;
|};

// Response types
public type SuccessResponse record {|
    string message;
    true success;
|};

public type ErrorResponse record {|
    string message;
    string? errorCode = ();
|};
